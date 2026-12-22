package mcp

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/FACorreiaa/postitheka/internal/db"
	"github.com/FACorreiaa/postitheka/internal/publisher"
	"github.com/FACorreiaa/postitheka/internal/ratelimit"
	"github.com/FACorreiaa/postitheka/internal/service"
)

// tools holds what every tool calls. It is shared by the three per-scope
// servers, so the publish limit is one bucket per user whichever key is used.
type tools struct {
	svc       *service.Service
	publicURL string
	posts     *ratelimit.Limiter
}

const (
	defaultPostLimit = 20
	maxPostLimit     = 50
)

// requireScope is who the key speaks for, refused unless its scope covers need.
// Each tool asks, though tools/list already hides what a key may not call: a
// client can name a tool it was never shown.
func requireScope(ctx context.Context, need service.AgentScope) (service.AgentCaller, error) {
	c, ok := callerFrom(ctx)
	if !ok {
		return service.AgentCaller{}, errors.New("not authenticated")
	}
	if !c.Scope.Allows(need) {
		return service.AgentCaller{}, fmt.Errorf("this key's scope is %s; this tool needs %s. Make a key with that scope in Postitheka's settings", c.Scope, need)
	}
	return c, nil
}

func readOnly(title string) *mcp.ToolAnnotations {
	return &mcp.ToolAnnotations{Title: title, ReadOnlyHint: true, IdempotentHint: true, OpenWorldHint: new(false)}
}

// ---------------------------------------------------------------------------
// read

type empty struct{}

type accountOut struct {
	ID          string `json:"id"`
	Platform    string `json:"platform"`
	DisplayName string `json:"display_name"`
	Brand       string `json:"brand,omitempty" jsonschema:"the product this account posts for, when the user set one"`
	// NeedsReconnect: the platform refused its credentials; posts to it are
	// refused until the user connects it again.
	NeedsReconnect bool `json:"needs_reconnect,omitempty" jsonschema:"true when the user must connect this account again before posting to it"`
}

type accountsOut struct {
	Accounts []accountOut `json:"accounts"`
}

type platformOut struct {
	Platform string    `json:"platform"`
	Connect  string    `json:"connect" jsonschema:"how the user connects an account: webhook or oauth"`
	Rules    rulesOut  `json:"rules"`
	Options  []option  `json:"options,omitempty" jsonschema:"text the user may set for this destination alone, keyed by option key, sent in the post's options"`
	Media    mediaRule `json:"media"`
}

type rulesOut struct {
	MaxTextLength    int    `json:"max_text_length"`
	TextCounting     string `json:"text_counting" jsonschema:"how max_text_length is measured: code_points, emoji_bytes or x_weighted"`
	MaxLinks         int    `json:"max_links" jsonschema:"distinct links allowed in the text; 0 means no limit"`
	RequiresText     bool   `json:"requires_text"`
	RequiresMedia    bool   `json:"requires_media"`
	MaxCommentLength int    `json:"max_comment_length" jsonschema:"0 means the platform takes no first comment"`
}

type mediaRule struct {
	MaxFiles      int      `json:"max_files"`
	MaxFileBytes  int64    `json:"max_file_bytes"`
	MaxVideoBytes int64    `json:"max_video_bytes,omitempty"`
	Types         []string `json:"types"`
	VideoAlone    bool     `json:"video_alone,omitempty" jsonschema:"a video must be the only file"`
}

type option struct {
	Key       string `json:"key"`
	Label     string `json:"label"`
	MaxLength int    `json:"max_length"`
	Required  bool   `json:"required,omitempty"`
}

type platformsOut struct {
	Platforms []platformOut `json:"platforms"`
}

type listPostsIn struct {
	Limit int `json:"limit,omitempty" jsonschema:"how many posts, newest first; 1 to 50, default 20"`
}

type getPostIn struct {
	PostID string `json:"post_id" jsonschema:"a post id from list_posts"`
}

type targetOut struct {
	ID          string     `json:"id"`
	AccountID   string     `json:"account_id,omitempty" jsonschema:"absent when the account was disconnected, or for a post handed to another app"`
	Platform    string     `json:"platform"`
	Status      string     `json:"status" jsonschema:"pending, publishing, published, drafted (the platform holds it for its author), failed, handing_off or handed_off"`
	LastError   string     `json:"last_error,omitempty"`
	URL         string     `json:"url,omitempty" jsonschema:"the post on the platform, once published"`
	PublishedAt *time.Time `json:"published_at,omitempty"`
	// Interrupted: the last attempt died mid-request, so the post may be live.
	Interrupted   bool   `json:"interrupted,omitempty" jsonschema:"the last attempt was cut off; check the platform before sending again"`
	CommentStatus string `json:"comment_status,omitempty"`
	CommentURL    string `json:"comment_url,omitempty"`
	CommentError  string `json:"comment_error,omitempty"`
}

type postOut struct {
	ID           string      `json:"id"`
	Text         string      `json:"text"`
	FirstComment string      `json:"first_comment,omitempty"`
	Brand        string      `json:"brand,omitempty" jsonschema:"the brand the user wrote it under, if any"`
	MediaIDs     []string    `json:"media_ids"`
	ScheduledAt  time.Time   `json:"scheduled_at"`
	CreatedAt    time.Time   `json:"created_at"`
	Targets      []targetOut `json:"targets" jsonschema:"one per destination, each with its own outcome"`
}

type postsOut struct {
	Posts []postOut `json:"posts"`
}

func (t *tools) registerRead(s *mcp.Server) {
	mcp.AddTool(s, &mcp.Tool{
		Name:        "list_accounts",
		Description: "List the user's connected accounts: the destinations a post can go to. Use their ids as account_ids.",
		Annotations: readOnly("List accounts"),
	}, func(ctx context.Context, _ *mcp.CallToolRequest, _ empty) (*mcp.CallToolResult, accountsOut, error) {
		c, err := requireScope(ctx, service.ScopeRead)
		if err != nil {
			return nil, accountsOut{}, err
		}
		rows, err := t.svc.ListAccounts(ctx, c.UserID)
		if err != nil {
			return nil, accountsOut{}, err
		}
		out := accountsOut{Accounts: []accountOut{}}
		for _, a := range rows {
			out.Accounts = append(out.Accounts, accountOut{
				ID: a.ID.String(), Platform: a.Platform, DisplayName: a.DisplayName,
				Brand: deref(a.Brand), NeedsReconnect: a.NeedsReconnectAt.Valid,
			})
		}
		return nil, out, nil
	})

	mcp.AddTool(s, &mcp.Tool{
		Name: "list_platforms",
		Description: "List the platforms this server publishes to, with each one's limits (text length and how it is counted, " +
			"links, files, first comment). The limits come from each platform's own documentation.",
		Annotations: readOnly("List platforms and their limits"),
	}, func(ctx context.Context, _ *mcp.CallToolRequest, _ empty) (*mcp.CallToolResult, platformsOut, error) {
		if _, err := requireScope(ctx, service.ScopeRead); err != nil {
			return nil, platformsOut{}, err
		}
		out := platformsOut{Platforms: []platformOut{}}
		for _, p := range t.svc.Platforms() {
			out.Platforms = append(out.Platforms, t.platform(p))
		}
		return nil, out, nil
	})

	mcp.AddTool(s, &mcp.Tool{
		Name:        "list_posts",
		Description: "List the user's posts, newest first, each with what happened on every destination.",
		Annotations: readOnly("List posts"),
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in listPostsIn) (*mcp.CallToolResult, postsOut, error) {
		c, err := requireScope(ctx, service.ScopeRead)
		if err != nil {
			return nil, postsOut{}, err
		}
		limit := defaultPostLimit
		if in.Limit != 0 {
			limit = min(max(in.Limit, 1), maxPostLimit)
		}
		views, err := t.svc.ListPosts(ctx, c.UserID, "", limit)
		if err != nil {
			return nil, postsOut{}, err
		}
		out := postsOut{Posts: []postOut{}}
		for _, v := range views {
			out.Posts = append(out.Posts, toPost(v))
		}
		return nil, out, nil
	})

	mcp.AddTool(s, &mcp.Tool{
		Name:        "get_post",
		Description: "Get one post with its outcome on every destination: published (with a link), drafted, failed (with the reason) or still on its way.",
		Annotations: readOnly("Get a post"),
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in getPostIn) (*mcp.CallToolResult, postOut, error) {
		c, err := requireScope(ctx, service.ScopeRead)
		if err != nil {
			return nil, postOut{}, err
		}
		id, err := uuid.Parse(in.PostID)
		if err != nil {
			return nil, postOut{}, errors.New("post_id is not a post id")
		}
		view, err := t.svc.GetPost(ctx, c.UserID, id)
		if errors.Is(err, service.ErrNotFound) {
			return nil, postOut{}, errors.New("no such post")
		}
		if err != nil {
			return nil, postOut{}, err
		}
		return nil, toPost(view), nil
	})
}

func (t *tools) platform(p publisher.Publisher) platformOut {
	r := p.Rules()
	connect := "webhook"
	if t.svc.ConnectsByOAuth(p.Platform()) {
		connect = "oauth"
	}
	out := platformOut{
		Platform: string(p.Platform()),
		Connect:  connect,
		Rules: rulesOut{
			MaxTextLength:    r.MaxTextLength,
			TextCounting:     string(r.TextCounting),
			MaxLinks:         r.MaxLinks,
			RequiresText:     r.RequiresText,
			RequiresMedia:    r.RequiresMedia,
			MaxCommentLength: r.MaxCommentLength,
		},
		Media: mediaRule{
			MaxFiles: r.MaxMedia, MaxFileBytes: r.MaxMediaBytes, MaxVideoBytes: r.MaxVideoBytes,
			Types: r.MediaTypes, VideoAlone: r.VideoAlone,
		},
	}
	if out.Rules.TextCounting == "" {
		out.Rules.TextCounting = string(publisher.CountCodePoints)
	}
	if out.Media.Types == nil {
		out.Media.Types = []string{}
	}
	for _, o := range r.Options {
		out.Options = append(out.Options, option{Key: o.Key, Label: o.Label, MaxLength: o.MaxLength, Required: o.Required})
	}
	return out
}

// ---------------------------------------------------------------------------
// draft

// postIn is a post as an assistant writes it: the body of POST /v1/posts,
// without assisted destinations (a handoff happens on the user's phone).
type postIn struct {
	Text         string                       `json:"text,omitempty"`
	FirstComment string                       `json:"first_comment,omitempty" jsonschema:"posted under the post once it is out, where the platform takes one: hashtags and links"`
	AccountIDs   []string                     `json:"account_ids" jsonschema:"ids from list_accounts: where the post goes"`
	MediaIDs     []string                     `json:"media_ids,omitempty" jsonschema:"files already uploaded to Postitheka, in order. There is no upload tool"`
	Options      map[string]map[string]string `json:"options,omitempty" jsonschema:"per account id, the options its platform lists in list_platforms, such as a Discord forum post's title"`
}

type checkOut struct {
	OK      bool       `json:"ok" jsonschema:"true when every chosen destination would accept the post"`
	Message string     `json:"message"`
	Issues  []issueOut `json:"issues,omitempty"`
}

type issueOut struct {
	AccountID string `json:"account_id,omitempty"`
	Platform  string `json:"platform,omitempty"`
	Field     string `json:"field"`
	Message   string `json:"message"`
}

type draftOut struct {
	ComposerURL string `json:"composer_url" jsonschema:"opens the post in Postitheka's composer, signed in, ready for the user to press Publish"`
	Message     string `json:"message"`
}

func (t *tools) registerDraft(s *mcp.Server) {
	mcp.AddTool(s, &mcp.Tool{
		Name: "check_post",
		Description: "Check a post against every chosen destination's rules without storing or sending anything. " +
			"Returns every issue at once; a post is accepted only if no destination objects.",
		Annotations: readOnly("Check a post"),
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in postIn) (*mcp.CallToolResult, checkOut, error) {
		c, err := requireScope(ctx, service.ScopeDraft)
		if err != nil {
			return nil, checkOut{}, err
		}
		post, err := in.toService()
		if err != nil {
			return nil, checkOut{}, err
		}
		err = t.svc.CheckPost(ctx, c.UserID, post)
		var ve *service.ValidationError
		if errors.As(err, &ve) {
			return nil, checkOut{OK: false, Message: issuesText(ve), Issues: issues(ve)}, nil
		}
		if err != nil {
			return nil, checkOut{}, err
		}
		return nil, checkOut{OK: true, Message: "Every chosen destination would accept this post. Nothing was stored or sent."}, nil
	})

	mcp.AddTool(s, &mcp.Tool{
		Name: "create_draft",
		Description: "Prepare a post for the user to publish: it is checked as check_post does and, if every destination accepts it, " +
			"you get a link that opens it in Postitheka's composer. Nothing is stored or sent; the user presses Publish. " +
			"Files are not carried over: the user attaches them in the composer.",
		Annotations: &mcp.ToolAnnotations{Title: "Prepare a post", ReadOnlyHint: true, OpenWorldHint: new(false)},
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in postIn) (*mcp.CallToolResult, draftOut, error) {
		c, err := requireScope(ctx, service.ScopeDraft)
		if err != nil {
			return nil, draftOut{}, err
		}
		post, err := in.toService()
		if err != nil {
			return nil, draftOut{}, err
		}
		err = t.svc.CheckPost(ctx, c.UserID, post)
		var ve *service.ValidationError
		if errors.As(err, &ve) {
			return nil, draftOut{}, errors.New(issuesText(ve))
		}
		if err != nil {
			return nil, draftOut{}, err
		}
		msg := "Open the link to review the post in Postitheka and press Publish. Nothing has been posted."
		if len(in.MediaIDs) > 0 {
			msg += " Attach the photos or video again in the composer: files are not carried in the link."
		}
		return nil, draftOut{ComposerURL: composerURL(t.publicURL, in), Message: msg}, nil
	})
}

// composerURL carries the post in the URL's fragment, which the browser never
// sends to a server, so the text does not land in an access log. The web
// composer reads it once and drops it (web/src/draft-link.ts).
func composerURL(base string, in postIn) string {
	b, _ := json.Marshal(struct {
		V            int                          `json:"v"`
		Text         string                       `json:"text,omitempty"`
		FirstComment string                       `json:"first_comment,omitempty"`
		AccountIDs   []string                     `json:"account_ids,omitempty"`
		Options      map[string]map[string]string `json:"options,omitempty"`
	}{1, in.Text, in.FirstComment, in.AccountIDs, in.Options})
	return base + "/#draft=" + base64.RawURLEncoding.EncodeToString(b)
}

// ---------------------------------------------------------------------------
// publish

type publishIn struct {
	postIn
	IdempotencyKey string     `json:"idempotency_key" jsonschema:"any unique string, 1 to 255 characters. Send the same one when retrying this post: a repeat returns the post already created instead of posting again"`
	ScheduledAt    *time.Time `json:"scheduled_at,omitempty" jsonschema:"RFC 3339 time to publish at; absent or past means now"`
}

func (t *tools) registerPublish(s *mcp.Server) {
	mcp.AddTool(s, &mcp.Tool{
		Name: "publish_post",
		Description: "Publish a post to the chosen accounts, now or at scheduled_at. Only when the user asked for this exact post " +
			"to go out. It is checked against every destination first; if any would reject it, nothing is stored or sent. " +
			"Reuse idempotency_key on a retry so the post is never sent twice. Then follow it with get_post.",
		Annotations: &mcp.ToolAnnotations{Title: "Publish a post", DestructiveHint: new(false), IdempotentHint: true, OpenWorldHint: new(true)},
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in publishIn) (*mcp.CallToolResult, postOut, error) {
		c, err := requireScope(ctx, service.ScopePublish)
		if err != nil {
			return nil, postOut{}, err
		}
		if ok, wait := t.posts.Allow(c.UserID.String()); !ok {
			return nil, postOut{}, fmt.Errorf("too many posts; wait %d seconds and try again with the same idempotency_key", int(wait.Seconds()+0.5))
		}
		post, err := in.toService()
		if err != nil {
			return nil, postOut{}, err
		}
		// The key is required here though optional on the API: an assistant
		// retries on its own, and without one a retry after a lost answer is
		// a second post.
		if strings.TrimSpace(in.IdempotencyKey) == "" {
			return nil, postOut{}, errors.New("idempotency_key is required")
		}
		post.IdempotencyKey = &in.IdempotencyKey
		post.ScheduledAt = in.ScheduledAt
		view, err := t.svc.CreatePost(ctx, c.UserID, post)
		var ve *service.ValidationError
		if errors.As(err, &ve) {
			return nil, postOut{}, errors.New(issuesText(ve))
		}
		var br *service.BadRequest
		if errors.As(err, &br) {
			return nil, postOut{}, errors.New(br.Message)
		}
		if err != nil {
			return nil, postOut{}, err
		}
		return nil, toPost(view), nil
	})
}

// ---------------------------------------------------------------------------
// conversions

func (in postIn) toService() (service.CreatePostInput, error) {
	out := service.CreatePostInput{Text: in.Text, FirstComment: in.FirstComment}
	for i, raw := range in.AccountIDs {
		id, err := uuid.Parse(raw)
		if err != nil {
			return out, fmt.Errorf("account_ids[%d] is not an account id; use list_accounts", i)
		}
		out.AccountIDs = append(out.AccountIDs, id)
	}
	for i, raw := range in.MediaIDs {
		id, err := uuid.Parse(raw)
		if err != nil {
			return out, fmt.Errorf("media_ids[%d] is not a file id", i)
		}
		out.MediaIDs = append(out.MediaIDs, id)
	}
	if len(in.Options) > 0 {
		out.Options = map[uuid.UUID]map[string]string{}
		for raw, values := range in.Options {
			id, err := uuid.Parse(raw)
			if err != nil {
				return out, errors.New("options must be keyed by account id")
			}
			out.Options[id] = values
		}
	}
	return out, nil
}

func issues(ve *service.ValidationError) []issueOut {
	out := make([]issueOut, 0, len(ve.Issues))
	for _, i := range ve.Issues {
		o := issueOut{Platform: i.Platform, Field: i.Field, Message: i.Message}
		if i.AccountID != nil {
			o.AccountID = i.AccountID.String()
		}
		out = append(out, o)
	}
	return out
}

// issuesText is the 422's issues as one message an assistant can relay.
func issuesText(ve *service.ValidationError) string {
	var b strings.Builder
	b.WriteString("The post would be rejected, so nothing was stored or sent:")
	for _, i := range ve.Issues {
		b.WriteString("\n- ")
		if i.Platform != "" {
			b.WriteString(i.Platform + ": ")
		}
		b.WriteString(i.Field + ": " + i.Message)
	}
	return b.String()
}

func toPost(v service.PostView) postOut {
	p := postOut{
		ID:           v.Post.ID.String(),
		Text:         v.Post.Text,
		FirstComment: deref(v.Post.FirstComment),
		Brand:        deref(v.Post.Brand),
		MediaIDs:     []string{},
		ScheduledAt:  v.Post.ScheduledAt,
		CreatedAt:    v.Post.CreatedAt,
		Targets:      []targetOut{},
	}
	for _, id := range v.MediaIDs {
		p.MediaIDs = append(p.MediaIDs, id.String())
	}
	for _, t := range v.Targets {
		p.Targets = append(p.Targets, toTarget(t))
	}
	return p
}

func toTarget(t db.PostTarget) targetOut {
	out := targetOut{
		ID:            t.ID.String(),
		Platform:      t.Platform,
		Status:        t.Status,
		LastError:     deref(t.LastError),
		URL:           deref(t.RemoteUrl),
		Interrupted:   t.Interrupted,
		CommentStatus: deref(t.CommentStatus),
		CommentURL:    deref(t.CommentUrl),
		CommentError:  deref(t.CommentError),
	}
	if t.AccountID.Valid {
		out.AccountID = t.AccountID.UUID.String()
	}
	if t.PublishedAt.Valid {
		out.PublishedAt = &t.PublishedAt.Time
	}
	return out
}

func deref(s *string) string {
	if s == nil {
		return ""
	}
	return *s
}
