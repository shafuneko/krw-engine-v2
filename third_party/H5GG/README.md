# H5GG JavaScript API documentation (vendored, MIT)

This directory keeps only the H5GG JavaScript API documents and license from
[H5GG](https://github.com/H5GG/H5GG):

- `h5gg-js-doc.js` (original)
- `h5gg-js-doc-en.js` (English)
- `h5gg-js-doc-ja.js` (Japanese)
- `LICENSE` (MIT, Copyright (c) 2023 RootHide)

KRW Engine v3 implements an H5GG-compatible JavaScript API **natively** in
`engine/h5gg_engine.m` and exposes it to the in-app JavaScriptCore brain
(`engine/engine_js.m`): `h5gg.require`, `setFloatTolerance`, `searchNumber` /
`searchExact`, `next`, `searchNearby`, `getValue`, `setValue`, `editAll`,
`getResults`, `getResultsCount`, `clearResults`, `getRangesList`,
`getProcList`, `setTargetProc`, `getLocalScripts`, plus the `hud.*` /
`h5gg.hud.*` staging stubs (`engine/hud_stage.c` + `Floating/FloatingHUD.m`).

The H5GG HTML UI assets (`Index.html`, `Index-en.html`, `Index-ja.html`,
`initial.js`, `jquery.min.js`), the H5GG standalone-app / GlobalView overlay
model, and the `/ui/*` + `/h5gg` loopback routes have been **removed** from
this clean app. KRW Engine uses its own native SwiftUI UI, its own in-app JSC
brain, and its own LAN MCP server. These JS documents are bundled only as a
reference for script authors.
