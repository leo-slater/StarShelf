# StarShelf

An AI-powered manager for your GitHub stars, as a native SwiftUI iOS app (iOS 17+).

## Features

- **Sync**: downloads every starred repo through the GitHub REST API, 100 per page, with `starred_at`.
  - *Quick Sync* (pull to refresh) stops at the first page whose repos are all already known, and sends an ETag so an unchanged first page costs no rate limit.
  - *Full Sync* refreshes everything and removes repos you've unstarred elsewhere.
  - Rate limits: honours `Retry-After` and `X-RateLimit-Reset` (waits up to 15 min), retries 5xx and network errors with backoff.
- **Local library** in SwiftData.
- **AI analysis** with any OpenAI-compatible `/chat/completions` endpoint (default: OpenRouter, `z-ai/glm-5.3`):
  one-line summary, 3–6 tags and one category from your editable list.
  - Batched (N repos per request, N parallel requests), with pause, resume, stop, a progress bar and a log.
  - Retries with exponential backoff. A failing batch is retried one repo at a time; failures can be retried later.
  - Reasoning models: configurable timeout (default 300 s, up to 30 min), `<think>` blocks are stripped, JSON is pulled out of prose or code fences, and `reasoning` fields are used as a fallback when `content` is empty.
  - Optional README excerpt for better summaries.
- **Search**: instant local search over name, description, summary, tags, topics and category, plus language, category and tag filters and sort options.
- **Ask**: a natural-language question. The AI picks the best matches from your library and says why each one fits.
- **Repo detail**: summary, editable tags, editable category with a lock (the AI never overwrites a locked category), open on GitHub, share, unstar.
- **Export and import** the whole library, including AI data and categories, as JSON. Import merges by repo id.
- The GitHub token and AI API key are stored in the Keychain.

## GitHub token

- Classic PAT: no scopes are needed to read public stars. Add `public_repo` (or `repo`) to unstar.
- Fine-grained PAT: give it the **Starring** user permission, read and write.

## Building (no Mac needed)

`.github/workflows/build.yml` runs on `macos-latest` on every push:

1. `xcodegen generate` from `project.yml` (no `.xcodeproj` is committed).
2. `xcodebuild … -sdk iphoneos CODE_SIGNING_ALLOWED=NO build`
3. Packages `Payload/StarShelf.app` into `StarShelf.ipa`.
4. Uploads the IPA as a workflow artifact and attaches it to a release:
   - Pushing a `v*` tag (for example `git tag v1.0.0 && git push --tags`) makes a normal release.
   - Any other push updates a rolling pre-release called `build-<branch>`.

The IPA is unsigned. Sideload it with Feather (or another signer).
