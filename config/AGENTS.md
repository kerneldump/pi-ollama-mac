# Environment notes (pi.dev container)

- You are running inside a container. The working directory `/workspace` is shared with the user's Mac (`~/pi-workspace` by default); create all files there.

## Lean 4 + Mathlib

- Write proofs as single `.lean` files in `/workspace`, starting with `import Mathlib` (or narrower `Mathlib.*` imports).
- Verify them with `lean-check <file.lean>`. It compiles the file against a prebuilt Mathlib and fails on any error or any remaining `sorry`. A proof is done only when `lean-check` prints `OK`.
- Do not run `lake new`, `lake init`, `lake update` or `lake exe cache get` in `/workspace`. Mathlib is already set up in `~/.lean/MathlibEnv`, and a per-project copy would download about 5 GB.
- If `lean-check` reports that Lean is not set up, ask the user to run `make lean-setup` on the Mac.
