# Vendored Preact and htm

Plain ES modules from the npm registry tarballs, checked against the registry's integrity hash.
No Node or bundler is needed. The only edit: hooks.mjs imports "./preact.mjs" instead of "preact",
and source map comments are removed.

| File | Package | Version | Tarball integrity |
|---|---|---|---|
| `preact.mjs` | `preact` (`dist/preact.mjs`) | 11.3.0 | `sha512-wVrk8JgYg6prRFvdGssPI+ZDFNKc5sAlihtovQ/9ZiLYgqctQMGCzlXuPUeYuAO7WwjTPLhvsrD+xMrHZqdKfg==` |
| `hooks.mjs` | `preact` (`hooks/dist/hooks.mjs`) | 11.3.0 | `sha512-wVrk8JgYg6prRFvdGssPI+ZDFNKc5sAlihtovQ/9ZiLYgqctQMGCzlXuPUeYuAO7WwjTPLhvsrD+xMrHZqdKfg==` |
| `htm.mjs` | `htm` (`dist/htm.module.js`) | 3.1.1 | `sha512-983Vyg8NwUE7JkZ6NmOqpCZ+sh1bKv2iYTlUkzlWmA5JD2acKoxd4KVxbMmxX/85mtfdnDmTFoNKcg5DGAvxNQ==` |
| `signals-core.mjs` | `@preact/signals-core` (`dist/signals-core.mjs`) | 1.15.0 | `sha512-iYhZ8rLdxFjzrBhQol4fKeSgYUJzjVEqeYeIJdT6EbcFSOpbMtA6org/SdJ2mBxVqvRJVdRD67SH+kKGpNTlMg==` |
| `signals.mjs` | `@preact/signals` (`dist/signals.mjs`) | 2.12.0 | `sha512-7WhK67IFwHdzpKZftNpzRZWMXq27+sJoP7MtlepdZAMB6UW2U2hQc7mJ5RbtbJem5zzd5EM4+MA/S7Nmu8iQig==` |
