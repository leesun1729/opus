// Bundles AMLL LyricPlayer + bridge into self-contained offline files in
// ../Resources/amll. Uses --ignore-scripts installed node_modules and stubs
// unused @pixi/* peer dependencies so Pixi/WebGL background code is not bundled.
import { build } from "esbuild";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.dirname(fileURLToPath(import.meta.url));
const outDir = path.resolve(root, "../Resources/amll");
fs.mkdirSync(outDir, { recursive: true });

const pixiStub = {
  name: "pixi-stub",
  setup(b) {
    b.onResolve({ filter: /^@pixi\// }, (args) => ({ path: args.path, namespace: "pixi-stub" }));
    b.onLoad({ filter: /.*/, namespace: "pixi-stub" }, () => ({
      loader: "js",
      contents: `
        export class Application {}
        export class Container {}
        export class Sprite {}
        export class BlurFilter {}
        export class BulgePinchFilter {}
        export class ColorMatrixFilter {}
        export const Texture = {};
        export const utils = {};
        export default {};
      `,
    }));
  },
};

await build({
  entryPoints: [path.join(root, "src/main.js")],
  bundle: true,
  format: "iife",
  target: ["safari17"],
  minify: true,
  define: { "process.env.NODE_ENV": '"production"' },
  plugins: [pixiStub],
  outfile: path.join(outDir, "amll.js"),
  legalComments: "none",
});

const css = fs.readFileSync(
  path.join(root, "node_modules/@applemusic-like-lyrics/core/dist/style.css"),
  "utf8",
);

const overrides = `
html, body {
  margin: 0;
  padding: 0;
  width: 100%;
  height: 100%;
  overflow: hidden;
  background: transparent;
  -webkit-font-smoothing: antialiased;
}
body {
  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "PingFang SC", "Hiragino Sans GB", sans-serif;
}
#amll-root {
  position: fixed;
  inset: 0;
  overflow: hidden;
  background: transparent;
}
.amll-lyric-player {
  font-weight: 700;
  letter-spacing: 0;
  --lyric-line-padding-x: 14px;
  --amll-lp-line-padding-x: 14px;
  --amll-lp-line-width-aspect: 1;
}
.amll-lyric-player [data-amll-role="translation"] {
  font-weight: 500;
}
.amll-lyric-player [data-amll-role="romanization"] {
  font-weight: 500;
}
.amll-hide-trans [data-amll-role="translation"] {
  display: none !important;
}
/* Light mode: dark text on pastel background. plus-lighter would wash dark text
   toward white, so use normal compositing and dark hover tint. */
.amll-light .amll-lyric-player {
  mix-blend-mode: normal !important;
}
.amll-light .amll-lyric-player [class*="lyricMainLineBright"],
.amll-light .amll-lyric-player [class*="lyricMainLineDim"] {
  mix-blend-mode: normal !important;
}
.amll-light .amll-lyric-player [class*="lyricLineWrapper"]:not([class*="bottomLineWrapper"]):hover {
  background-color: rgba(0, 0, 0, 0.045) !important;
}
`;

fs.writeFileSync(path.join(outDir, "amll.css"), css + "\n" + overrides, "utf8");

const html = `<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
<link rel="stylesheet" href="amll.css">
<title>AMLL Lyrics</title>
</head>
<body>
<div id="amll-root"></div>
<script src="amll.js"></script>
</body>
</html>
`;
fs.writeFileSync(path.join(outDir, "index.html"), html, "utf8");

for (const [pkg, dest] of [
  ["core", "LICENSE-amll-core-AGPL-3.0.txt"],
  ["lyric", "LICENSE-amll-lyric-AGPL-3.0.txt"],
]) {
  const p = path.join(root, "node_modules/@applemusic-like-lyrics", pkg, "LICENSE");
  if (fs.existsSync(p)) fs.copyFileSync(p, path.join(outDir, dest));
}

const size = fs.statSync(path.join(outDir, "amll.js")).size;
console.log(`Built ${outDir} (amll.js ${(size / 1024).toFixed(1)} KB)`);
