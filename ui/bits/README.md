# react-bits components

Copied from https://github.com/DavidHDev/react-bits at 9dccc7e (`src/ts-default`).
They are under [their own licence](LICENSE.md), MIT with the Commons Clause. Keep them here, out of `aerogel/ui`.

Changed here: `VariableProximity.css` no longer loads or sets Roboto Flex, so the text keeps its own font.
`SpotlightCard.tsx` has a cast that Preact's types need.

md-bar usually starts the browser that all the tools share, without a GPU to save memory. So there is no WebGL, and
react-bits' effects that need it (most of its backgrounds) draw nothing.
