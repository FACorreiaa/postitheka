package config

import (
	"fmt"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/Netflix/go-env"
)

// rawEnv is every variable the app reads, as text. The numbers, booleans and
// durations stay text here too: go-env's own parse errors do not say which
// variable was wrong, and the parsers below do.
type rawEnv struct {
	Env                  string `env:"GO_ENV"`
	ListenAddr           string `env:"LISTEN_ADDR"`
	PublicURL            string `env:"PUBLIC_URL"`
	DatabaseURL          string `env:"DATABASE_URL"`
	AutoMigrate          string `env:"AUTO_MIGRATE"`
	TokenEncryptionKey   string `env:"TOKEN_ENCRYPTION_KEY"`
	S3Endpoint           string `env:"S3_ENDPOINT"`
	S3Region             string `env:"S3_REGION"`
	S3Bucket             string `env:"S3_BUCKET"`
	S3AccessKey          string `env:"S3_ACCESS_KEY"`
	S3SecretKey          string `env:"S3_SECRET_KEY"`
	S3UseSSL             string `env:"S3_USE_SSL"`
	PublishWorkers       string `env:"PUBLISH_WORKERS"`
	LinkedInClientID     string `env:"LINKEDIN_CLIENT_ID"`
	LinkedInClientSecret string `env:"LINKEDIN_CLIENT_SECRET"`
	ThreadsAppID         string `env:"THREADS_APP_ID"`
	ThreadsAppSecret     string `env:"THREADS_APP_SECRET"`
	InstagramAppID       string `env:"INSTAGRAM_APP_ID"`
	InstagramAppSecret   string `env:"INSTAGRAM_APP_SECRET"`
	FacebookAppID        string `env:"FACEBOOK_APP_ID"`
	FacebookAppSecret    string `env:"FACEBOOK_APP_SECRET"`
	XClientID            string `env:"X_CLIENT_ID"`
	XClientSecret        string `env:"X_CLIENT_SECRET"`
	TikTokClientKey      string `env:"TIKTOK_CLIENT_KEY"`
	TikTokClientSecret   string `env:"TIKTOK_CLIENT_SECRET"`
	PostHogAPIKey        string `env:"POSTHOG_API_KEY"`
	PostHogHost          string `env:"POSTHOG_HOST"`
	Mascot3DModelURL     string `env:"MASCOT_3D_MODEL_URL"`
	AppleBundleIDs       string `env:"APPLE_BUNDLE_IDS"`
	AppleWebClientID     string `env:"APPLE_WEB_CLIENT_ID"`
	GoogleIOSClientIDs   string `env:"GOOGLE_IOS_CLIENT_IDS"`
	GoogleWebClientID    string `env:"GOOGLE_WEB_CLIENT_ID"`
	LogLevel             string `env:"LOG_LEVEL"`
	LogFormat            string `env:"LOG_FORMAT"`
	ShutdownTimeout      string `env:"SHUTDOWN_TIMEOUT"`
}

// readEnviron takes a snapshot of the environment. It is called by each load
// and never cached, because main reads .env into the environment first.
func readEnviron() (rawEnv, error) {
	vars := env.EnvSet{}
	for _, entry := range os.Environ() {
		if k, v, ok := strings.Cut(entry, "="); ok {
			vars[k] = v
		}
	}
	var raw rawEnv
	if err := env.Unmarshal(vars, &raw); err != nil {
		return rawEnv{}, fmt.Errorf("config: read environment: %w", err)
	}
	return raw, nil
}

// The parsers below all read a blank value, unset or only spaces, as "use the
// default".

func parseText(raw, fallback string) string {
	if v := strings.TrimSpace(raw); v != "" {
		return v
	}
	return fallback
}

// parseList splits a comma-separated list, dropping blanks.
func parseList(raw string) []string {
	var out []string
	for v := range strings.SplitSeq(raw, ",") {
		if v = strings.TrimSpace(v); v != "" {
			out = append(out, v)
		}
	}
	return out
}

func parseInt(key, raw string, fallback int) (int, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return fallback, nil
	}
	v, err := strconv.Atoi(raw)
	if err != nil {
		return 0, fmt.Errorf("config: %s must be an integer, got %q", key, raw)
	}
	return v, nil
}

func parseDuration(key, raw string, fallback time.Duration) (time.Duration, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return fallback, nil
	}
	v, err := time.ParseDuration(raw)
	if err != nil {
		return 0, fmt.Errorf("config: %s must be a duration such as 30s or 2m, got %q", key, raw)
	}
	return v, nil
}

func parseBool(key, raw string, fallback bool) (bool, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return fallback, nil
	}
	v, err := strconv.ParseBool(raw)
	if err != nil {
		return false, fmt.Errorf("config: %s must be a boolean, got %q", key, raw)
	}
	return v, nil
}
