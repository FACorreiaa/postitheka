# Handoff

> One section per piece of work. Edit only yours, in the same push as the work, and remove it when it is merged and nothing is left. For work on a branch, that branch has the newer copy. This repo is public: nothing private goes in here.

The work list is `BACKLOG.md`, which also says what waits on the owner. This file says only where a piece of work stopped and what the next session needs to know.

## Android

*Written 2026-12-29 at `main` = `7196a3d`.*

**Not started, and not in the backlog.** The owner plans an Android app later. Nothing about its stack or timing is decided.

- [x] What the iPhone app does: `docs/parity-checklist.md`
- [ ] The owner decides when it starts. Then it gets a design and its own items in `BACKLOG.md`.
- [ ] Before starting, compare `docs/parity-checklist.md` with what changed on iPhone since the commit in its header.

**Worth knowing:** several iPhone items (IOS-002 to IOS-006) are built but marked unverified in `BACKLOG.md`, so the iPhone app is not yet a proven reference for them.

**Found in the iPhone app while writing the checklist, not fixed:**

- [ ] Signing out keeps the unsent draft in memory, so the next person to sign in before the app closes sees it. Deleting the account clears it (`AppModel.signOut`).
- [ ] A 401 on Publish or in the assistant keys screen says "Signed out" but leaves the person signed in (`Composer`, `ConnectView`).
- [ ] Sign in with Apple asks for the email, and `PrivacyInfo.xcprivacy` does not list it. Check before App Store review.

**Set up a laptop:** clone this repo and follow "Run it" in `README.md`.
