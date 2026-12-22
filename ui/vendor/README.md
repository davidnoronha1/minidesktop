# Vendored Preact and htm

Plain ES modules from the npm registry tarballs, checked against the registry's integrity hash.
No Node or bundler is needed. The only edit: hooks.mjs imports "./preact.mjs" instead of "preact",
and source map comments are removed.

| File | Package | Version | Tarball integrity |
|---|---|---|---|
| `preact.mjs` | `preact` (`dist/preact.mjs`) | 11.3.0 | `sha512-wVrk8JgYg6prRFvdGssPI+ZDFNKc5sAlihtovQ/9ZiLYgqctQMGCzlXuPUeYuAO7WwjTPLhvsrD+xMrHZqdKfg==` |
| `hooks.mjs` | `preact` (`hooks/dist/hooks.mjs`) | 11.3.0 | `sha512-wVrk8JgYg6prRFvdGssPI+ZDFNKc5sAlihtovQ/9ZiLYgqctQMGCzlXuPUeYuAO7WwjTPLhvsrD+xMrHZqdKfg==` |
| `htm.mjs` | `htm` (`dist/htm.module.js`) | 3.1.1 | `sha512-983Vyg8NwUE7JkZ6NmOqpCZ+sh1bKv2iYTlUkzlWmA5JD2acKoxd4KVxbMmxX/85mtfdnDmTFoNKcg5DGAvxNQ==` |
