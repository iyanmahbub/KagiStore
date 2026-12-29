# Auto — the signing router

`Auto` is the default signing backend and holds no signing code. It inspects each
package, chooses one of the three engines by declared capability, and records both
facts in the result: that `Auto` was selected, and which engine actually wrote the
signature.

| Rule (applied in order) | Backend | Why |
| --- | --- | --- |
| The request carries tweak payloads | Core | The hook pipeline signs the injected images too |
| Nested targets each need their own profile | Core | Per-target `.mobileprovision` binding |
| Neither, and the platform has Security.framework | Native | Shortest path: the platform's own signer |
| Neither, and there is no Security.framework | Standard | Parser-and-CMS path |

A fallback is a *start* decision: if the chosen engine cannot begin, the next one in
`AutoSigningPlan.fallbackChain` is tried. An engine that has already started is never
replaced, because two writers on one bundle produce a package that verifies nowhere.

Files:

- `Signing/AutoSigningPlan.swift` — the rules, as a value, with the reasons kept.
- `Signing/AutoSigner.swift` — runs the plan and reports it to the signing console.
