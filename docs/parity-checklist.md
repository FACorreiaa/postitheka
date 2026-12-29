# Parity checklist: iPhone to Android

One row per iPhone behaviour that a person can notice or that protects their data. Written from the Swift code at iOS commit `3ce4113` (2026-12-24). This repo holds no Android code and no decision about an Android stack; the only Android asset is an adaptive icon (`brand/README.md`).

**Ticking a row:** only when a named test or flow asserts it, or a recorded side-by-side check with the iPhone passed. Write the test's name or the date of the check in the row. Every row is open today.

**How:** `U` unit test, `M` device flow, `S` side by side with the iPhone. **Id** is the item in `BACKLOG.md`, where there is one. File names are in `ios/`. The Swift code decides: when it and a row disagree, fix the row. When the iPhone app changes, add a row or open one again.

The product rules behind these rows (all or nothing, never post twice, assisted publish) are in `CLAUDE.md`. What a client may call is in `api/openapi.yaml`, except sign-in, which is outside the spec (`ARCHITECTURE.md`, "Auth").

## Sign-in and session

Test cases to copy: `ProviderSignInTests`, `APITests`.

| ☐ | Behaviour | iPhone source | Id | How |
|---|---|---|---|---|
| ☐ | Sign in with Apple or with Google; each attempt makes a new nonce: the provider gets its SHA-256, the server the nonce and the provider's token. When the server refuses, its own message is shown | `SignInView`, `ProviderSignIn` | AUTH-001, AUTH-002, IOS-002 | U |
| ☐ | Closing the provider's sheet shows no error | `SignInView` | AUTH-001, AUTH-002 | M |
| ☐ | After a Google sign-in the app drops Google's session and keeps only its own token | `SignInView` | AUTH-002 | U |
| ☐ | A pasted API token is hidden, trimmed, must start with `pk_`, and is checked with the server; a refused one is not kept | `SignInView`, `AppModel` | IOS-002 | M |
| ☐ | The token is in the system's secure store, readable by background work, and never synced or moved to another device | `KeychainTokenStore` | | U |
| ☐ | A 401 while loading, on an account or brand action, or on cancelling or moving a post, returns to sign-in | `AppModel` | | U |
| ☐ | Sign out removes the token, the lists, the brand filter, the first-run skip and any shared files still waiting | `AppModel` | | U |
| ☐ | Privacy and Terms on the sign-in screen open the pages of the server the app talks to | `SignInView` | PRV-001 | M |

## First run and loading

Test cases to copy: `FirstRunTests` (kit and UI).

| ☐ | Behaviour | iPhone source | Id | How |
|---|---|---|---|---|
| ☐ | No connected account: a first-run screen replaces the tabs and lists every destination | `FirstRunView`, `FirstRun` | ONB-001 | M |
| ☐ | Until the first accounts list arrives only a spinner shows; if that load fails, the tabs show with the error | `PostithekaApp`, `FirstRun` | ONB-001 | U |
| ☐ | The first connected account closes it; disconnecting the last one later does not bring it back in that session | `FirstRun` | ONB-001 | U |
| ☐ | "Skip for now" is remembered on the device until sign-out | `FirstRun` | ONB-001 | U |
| ☐ | With no account the composer says WhatsApp and Reddit need none, and "Choose a destination" opens the first run again, even after a skip | `ComposerView`, `FirstRun` | ONB-001 | M |

## Composer: text and stamps

Test cases to copy: `RulesTests`, `ComposerTests`, `BrandsTests`. The Go and web tests hold the same counting cases.

| ☐ | Behaviour | iPhone source | Id | How |
|---|---|---|---|---|
| ☐ | Every limit comes from `GET /v1/platforms`; the app holds no platform's limits | `Rules`, `AppModel` | | U |
| ☐ | A chosen stamp lists everything its platform would refuse while the post is written; an unchosen stamp lists nothing | `ComposerView`, `Rules` | IOS-003 | U |
| ☐ | Text is counted as the server counts it: code points, emoji as bytes, or X's weights; the same link twice counts as one link | `Rules` | | U |
| ☐ | Video length, shape and width are checked, but only the values the file gave; limits read as "5 minutes", "1:30" | `Rules` | VID-001 | U |
| ☐ | Fields for one destination (Discord's forum post title) come from the rules, show under its chosen stamp, and are sent only for chosen stamps | `ComposerView`, `Composer` | OPT-001, DSC-001 | U |
| ☐ | When Publish is off, one line says why, in the order a person would fix it | `Composer` | IOS-003 | U |
| ☐ | An account that needs reconnecting says so, cannot be chosen, and is never published to, even if chosen before | `ComposerView`, `Composer` | ACC-001 | U |
| ☐ | A brand picker shows once any account has a brand; a stamp hidden by it is not published to, even if chosen; a brand no account carries any more falls back to All | `Composer`, `Brands` | BRAND-001 | U |
| ☐ | A first comment goes with the post; blank is not sent; over a chosen platform's limit it holds Publish | `Composer`, `Rules` | POST-002 | U |
| ☐ | A chosen stamp whose platform takes no comment says the post goes alone, and does not hold Publish | `Composer` | POST-002 | U |
| ☐ | A brand's default first comment fills in until the person writes their own, which it never replaces; one they cleared stays cleared until another brand is picked | `Composer` | BRAND-002 | U |

## Photos, videos and uploads

Test cases to copy: `AttachTests`, `VideoPlanTests`, `VideoConverterTests`, `UploaderTests`, `BackgroundUploadTests`.

| ☐ | Behaviour | iPhone source | Id | How |
|---|---|---|---|---|
| ☐ | The picker takes photos and videos, ten at a time | `ComposerView` | IOS-003 | M |
| ☐ | A photo is uploaded as JPEG; a shared picture that cannot be read goes up as it is, for the stamps to judge | `MediaImport` | IOS-003, IOS-005 | U |
| ☐ | A video's length and its size as shown, after rotation, are read from the file and declared with the upload | `VideoFacts`, `API` | VID-001 | U |
| ☐ | A video is left alone, copied into an MP4, or encoded to H.264 and AAC, decided from the rules alone; one that cannot be converted is uploaded as it is | `VideoPlan`, `Composer` | IOS-004 | U |
| ☐ | Pixels follow every platform offered; file size follows the stamps chosen at that moment, counting the post's other files; a video too long to look good within every limit is not shrunk | `VideoPlan` | IOS-004 | U |
| ☐ | A converted video fits its limit (made again, smaller, if it came out over), is upright and keeps its sound | `VideoConverter` | IOS-004 | U |
| ☐ | An HDR recording looks normal after converting | `VideoConverter` | IOS-004 | S |
| ☐ | A converted or re-wrapped video does not say where it was recorded | `VideoConverter` | IOS-004 | U |
| ☐ | A stamp chosen after the upload that finds the video too heavy offers "Make the video fit", only if a smaller copy would pass; the copy is made on a tap, from the original | `Composer`, `ComposerView` | IOS-004 | U |
| ☐ | A file uploads as soon as it is attached, straight to storage with the headers the server gave, never through the API | `Composer`, `Uploader` | IOS-004 | U |
| ☐ | An upload goes on while the app is off screen | `BackgroundUploader` | IOS-004 | M |
| ☐ | An upload address that expired (403) is asked for again once, and so is one whose request got no answer; a second failure is shown | `Composer` | IOS-004 | U |
| ☐ | "Converting" and "Uploading" show progress on the thumbnail and in a bar; a failed file shows its reason and holds Publish | `ComposerView` | IOS-004 | S |
| ☐ | Removing a file stops its conversion or upload and deletes the local copies | `Composer` | IOS-004 | U |
| ☐ | Local copies stay out of backups and are deleted after publishing, unless another app still needs them; the next launch deletes what is left and cancels its uploads | `MediaImport`, `Composer`, `PostithekaApp` | IOS-004 | U |

## Shared from other apps

Test cases to copy: `SharedInboxTests`, `ShareExtensionTests`.

| ☐ | Behaviour | iPhone source | Id | How |
|---|---|---|---|---|
| ☐ | Postitheka is offered for photos and videos only, at most ten of each | `ShareInfo.plist` | IOS-005 | M |
| ☐ | It says how many files were added and how many could not be read, or that nothing was; cancelling removes what was copied | `ShareViewController` | IOS-005 | M |
| ☐ | Shared files are attached once, in the order shared, and the app goes to the composer | `AppModel`, `SharedInbox` | IOS-005 | M |
| ☐ | They wait until the person is signed in and the rules are loaded | `AppModel` | IOS-005 | U |
| ☐ | A half-copied file is never attached, and is deleted after a day | `SharedInbox` | IOS-005 | U |

## Publish and schedule

Test cases to copy: `ComposerTests`, `APITests`, `PublishFlowTests`.

| ☐ | Behaviour | iPhone source | Id | How |
|---|---|---|---|---|
| ☐ | Publishing the same post again after a lost answer reuses its `Idempotency-Key`, and the message says it will not post twice; any change to the post makes a new key | `Composer` | IOS-003, API-001 | U |
| ☐ | A refused post stays in the composer; each issue shows on its stamp, the rest below | `Composer`, `ComposerView` | IOS-003 | U |
| ☐ | A published post clears the text, comment, files, options and time; the chosen accounts and brand stay, WhatsApp and Reddit are unticked | `Composer` | IOS-003 | U |
| ☐ | Schedule is off at first, proposes an hour from now, takes no past time, and renames the button "Schedule" | `ComposerView` | | M |
| ☐ | A post is filed under the brand it was written under; under All it has none | `Composer` | BRAND-002 | U |

## Assisted publish: WhatsApp and Reddit

Test cases to copy: `ComposerTests`, `PublishFlowTests`.

| ☐ | Behaviour | iPhone source | Id | How |
|---|---|---|---|---|
| ☐ | Both stamps are always listed, need no account, and either alone is enough to publish | `ComposerView`, `Composer` | IOS-006, RDT-002 | U |
| ☐ | A stamp says when its app is not installed, and can still be chosen | `ComposerView`, `ShareSheet` | IOS-006, RDT-002 | S |
| ☐ | A post with one of them cannot be scheduled; the stamp says why and Publish is held | `Composer` | IOS-006 | U |
| ☐ | Once the server has the post, the app offers its text and files to the other app; the person sends it | `ShareSheet` | IOS-006, RDT-002 | M |
| ☐ | With both chosen, the second follows the first, and each is reported alone | `Composer`, `ShareSheet` | RDT-002 | M |
| ☐ | It counts as sent only when that platform's own app finished; cancelling or picking another app is "Not sent" | `ShareSheet` | IOS-006, RDT-002 | M |
| ☐ | The first comment is not handed over, and the stamp says so | `ComposerView` | POST-002 | S |
| ☐ | A report that comes after the server stopped waiting says to check the other app; a report that fails never opens the sheet again | `API`, `Composer` | IOS-006 | U |

## Sent

Test cases to copy: `BrandsTests` (kit and UI), `APITests`, `ComposerTests`.

| ☐ | Behaviour | iPhone source | Id | How |
|---|---|---|---|---|
| ☐ | Shows the newest 20 posts, with no more to load; pull to refresh | `SentView`, `API` | IOS-003 | M |
| ☐ | Reloads every 2 s only while it is on screen and a post or a first comment is on its way; stopping shows no error | `SentView`, `AppModel` | IOS-003 | U |
| ☐ | Each destination has its status in words: Queued, Retrying, Sending, Published, Not sent, On the phone, Sent, Draft; with the reason and an Open link when there is one | `SentView` | IOS-003 | U |
| ☐ | A draft is never called published, and says to finish it in the platform's app | `SentView` | TT-001 | U |
| ☐ | The first comment has its own line: waiting, retrying, posting, posted, or not sent and why | `Rules`, `SentView` | POST-002 | U |
| ☐ | The server filters by brand; an answer for a brand no longer on screen is dropped; publishing under another brand puts Sent back on All, so the new post is seen | `AppModel`, `SentView` | BRAND-002 | U |
| ☐ | Cancel and Reschedule are offered only while every destination is still pending; Cancel asks first | `SentView`, `API` | POST-001 | M |
| ☐ | If sending has started meanwhile, the server's reason is shown; a post already gone counts as cancelled | `API` | POST-001 | U |

## Accounts and destinations

Test cases to copy: `ConnectTests` (in `APITests`), `BrandsTests`, `DeleteAccountTests`.

| ☐ | Behaviour | iPhone source | Id | How |
|---|---|---|---|---|
| ☐ | A Connect row for each OAuth platform the server offers; it opens the platform's own page, https only, one at a time | `ConnectDestinations`, `API` | OAUTH-001 | M |
| ☐ | Closing that page says nothing; declined, expired and failed each have their own message | `Connect`, `AppModel` | OAUTH-001 | U |
| ☐ | A Discord channel is connected by its webhook address, with an optional name; a refusal keeps the form open and shows why | `ConnectDestinations` | FND-002 | M |
| ☐ | An account that stopped working says so; an OAuth one offers Reconnect, a Discord one says to connect the channel again | `AccountsView` | ACC-001 | M |
| ☐ | Disconnect does not ask first; the account's stamp goes and its posts stay in Sent | `AccountsView`, `AppModel` | | M |
| ☐ | A brand is set on an account or cleared, and its default first comment edited; a refusal is shown | `AccountsView` | BRAND-001, BRAND-002 | M |
| ☐ | Delete account is last, under its own heading, and asks first, listing what goes and what stays | `AccountsView` | AUTH-003 | M |
| ☐ | After deletion the draft and its files are gone, and the sign-in screen says the account is deleted | `AppModel`, `SignInView` | AUTH-003 | M |
| ☐ | A deletion without a clear answer says it is not confirmed; a 401 on trying again means it is done | `API` | AUTH-003 | U |

## AI assistant keys

Test cases to copy: `MCPSetupTests`.

| ☐ | Behaviour | iPhone source | Id | How |
|---|---|---|---|---|
| ☐ | A new key may read and prepare by default; publishing is off, warns when turned on, and turns off again after each key | `ConnectView` | MCP-001 | M |
| ☐ | The key is shown once, with a copy button; the setup message, to copy or share, holds the server's address and never the key | `ConnectView`, `MCPSetup` | MCP-001 | U |
| ☐ | Keys are listed with what they may do, their first characters, and last use or revocation; a working key can be revoked | `ConnectView` | MCP-001 | M |

## Rating prompt

Test cases to copy: `ReviewPrompterTests`.

| ☐ | Behaviour | iPhone source | Id | How |
|---|---|---|---|---|
| ☐ | Asks after successful posts on three different days, never in the first 24 hours, at most once in 120 days; a switch in Accounts, on at first, turns it off | `ReviewPrompter`, `AccountsView` | | U |
| ☐ | The first post asks at once, even on day one, and only once; the 120 days and the switch still hold | `ReviewPrompter` | | U |
| ☐ | It waits for the hand-off to another app to end, and never shows after the person left the composer | `ReviewPromptPresenter` | | M |

## Look, errors and accessibility

| ☐ | Behaviour | iPhone source | Id | How |
|---|---|---|---|---|
| ☐ | Dark only, in the palette of `brand/README.md`, from the launch screen on | `Shared/Brand`, `Info.plist` | | S |
| ☐ | No answer, an answer the app cannot read, and a refusal are different messages; a rate limit says how many seconds to wait | `API` | OPS-002 | U |
| ☐ | Server times are read with and without fractions of a second | `API` | | U |
| ☐ | The screen reader says which stamps are chosen, names Remove, Converting and Uploading, and skips the mascot | `ComposerView`, `SignInView` | | S |

## Has no direct Android equivalent

The behaviour must be kept; the mechanism cannot be copied. The last column is only a suggestion: nobody has decided any of it, and none of it has been tried.

| iPhone mechanism | Source | What must be kept | Suggestion, not decided |
|---|---|---|---|
| Background `URLSession`, which wakes the app when it is done | `Uploader`, `PostithekaApp` | An upload goes on off screen, is given up after a day, and can be cancelled | WorkManager or a user-started data transfer job |
| iOS takes the video encoder from an app off screen; borrowed background time finishes short work | `BackgroundWork` | A conversion stopped half way starts again on return, and the composer says to keep the app open | A foreground service, or the same restart |
| Share extension that leaves copies in a folder shared with the app, because it may not open the app | `ShareViewController`, `SharedInbox` | The rows in "Shared from other apps" | A share target that opens the composer directly |
| Share sheet that reports which app finished | `ShareSheet` | Never record "sent" without evidence that it was | Open the app directly, then ask the person whether they sent it. Check first what Android's share sheet reports: it is not known to say that a share was finished |
| Asking iOS whether `whatsapp://` and `reddit://` can be opened | `ShareSheet`, `Info.plist` | The "not installed" line on the stamp | Package visibility queries |
| Sign in with Apple, from the system | `SignInView` | Someone who signed up with Apple on the iPhone reaches the same account | Apple's web sign-in; its web client id is still waiting on the owner (AUTH-001) |
| GoogleSignIn package | `SignInView` | The nonce, and that Google's session is dropped after | Credential Manager |
| Web authentication session that ends on `postitheka://` | `ConnectDestinations`, `Connect` | The platform's page opens outside the app, and closing it is not an error | Custom Tabs and an app link |
| Keychain, this device only | `KeychainTokenStore` | The token row in "Sign-in and session" | A Keystore key, with the file left out of backups |
| Photos picker, HEIC photos, HEVC and HDR video, a Live Photo shared as its still | `MediaImport`, `SharedInbox` | Platforms get JPEG and H.264 with AAC; a shared item offered as both photo and video is taken as the photo | The system photo picker and Media3 Transformer |
| 3D mascot in RealityKit | `Mascot3DView`, `MascotMotion` | On sign-in in test builds only (BRD-001). The flat one shows until the first frame, and stays with reduced motion, in low power, or if the model fails | The flat mascot alone until BRD-001 is decided |
| StoreKit's rating request; iOS decides whether it shows | `ReviewPromptPresenter` | The rows in "Rating prompt" | Play In-App Review |
| Swipe actions, the only way to disconnect, set a brand, revoke a key, cancel or reschedule | `AccountsView`, `SentView`, `ConnectView` | Every action can be reached, also with a screen reader | A menu on each row |
| Privacy manifest: no tracking, no analytics in the app | `PrivacyInfo.xcprivacy` | The same, and declared | Play's Data safety form |
| App Store wording: no assistant named in a headline, no price link in the guide opened from the app | `ConnectView`, `MCPSetup` | Check against Play's own rules before changing | |

The server knows two clients, `web` and `ios`: connecting an account refuses any other name, and signing in records any other as web. Signing in also checks that the provider's token was made for a client id the server lists, and it lists only iOS and web ones (`ARCHITECTURE.md`, "Auth"). Settle both before writing either screen.

## Not in the iPhone app

So nobody looks for a missing row:

- Sending a failed destination again. The API and the web have it (WEB-001).
- A draft that survives the app being closed (IOS-004). It lives in memory. Signing out does not clear it either, only deleting the account does: decide what Android should do rather than copy that.
- Returning to sign-in on a 401 from Publish, an upload or the assistant keys screen. The message shows and the person stays where they are.
- Trimming a video, reordering files, editing a scheduled post's text or files, renaming a brand.
- A tablet or landscape layout, a light theme, or any language but English.
