# Contributing

## Branch names

Use a lowercase type prefix and a short, hyphenated description:

- `feat/<description>` for user-facing capabilities
- `fix/<description>` for corrections
- `chore/<description>` for maintenance and tooling
- `refactor/<description>` for behavior-preserving structural changes

Keep branches focused and submit changes through a pull request. Each PR branch must contain exactly one commit ahead of its target branch; amend that commit as changes are reviewed so the preview and eventual merge remain clean. Target the repository's designated integration branch unless the maintainers direct otherwise.

## Commit messages

Follow Conventional Commits:

```text
<type>(optional-scope): <imperative summary>

[optional explanatory body]
```

Use types such as `feat`, `fix`, `chore`, `refactor`, `test`, and `docs`. Keep the subject concise, use imperative wording, and explain motivation or compatibility impact in the body when useful. Subjects must not end with generated pull-request suffixes such as `(#12)`. Do not hardcode personal names or usernames in source, configuration, automation, or commit-message text; resolve identities from GitHub context or existing commit metadata.

## Merge policy

Pull requests are squash-merged. Use a final squash title that follows Conventional Commit format so the resulting history remains readable and consistent.

## Dependabot updates

GitHub Actions dependency updates are grouped into one consolidated Dependabot pull request. The auto-merge workflow processes Dependabot pull requests sequentially and uses each PR title as the squash-commit subject after removing any trailing generated PR number such as `(#12)`. Keep dependency commit subjects clean and consistent with the Conventional Commit format; do not retain generated PR-number suffixes.

## Commit trailers

Commits must have one primary author and must not include `Co-authored-by:` trailers. Do not add generated, tooling, or assistant attribution trailers. Keep any other trailers accurate and relevant to the change. `commit-hygiene.yml` runs on updates to `develop`, `staging`, and `main`; it removes trailing pull-request number suffixes such as `(#12)` and all `Co-authored-by:` lines. It otherwise preserves the subject and body, uses the current repository owner as the amended author name, retains the original primary author's email, and marks the amended commit `[skip ci]`.

## Code comments

Keep comments technical and minimal. Use `// MARK: -` only to separate structural sections; document public protocols, models, and engine entry points with concise single-line `///` DocC comments. Avoid boilerplate headers and conversational comments. Add concise `// Thread-safe:` or `// SAFETY:` rationale immediately above unsafe concurrency or C-interop constructs, and scope tracking items as `// TODO: [Module] ...` or `// FIXME: [Module] ...`. Use a single-line `// swiftlint:disable:next <rule>` with a brief technical reason only when a suppression is necessary.
