# Architecture

KagiStore is an iOS 17+ Swift 6 application. XcodeGen generates the Xcode project from `project.yml`; build settings live in `config/`. Reusable capabilities are isolated into six local Swift packages. The app and widget targets depend on these package boundaries, while unit tests cover app configuration. CI is intentionally manual-trigger only.

Repository automation uses `commit-hygiene.yml` to normalize pushed commit messages and `clean-merge.yml` to sanitize and squash-merge approved pull requests. Both derive repository identity from GitHub context.
