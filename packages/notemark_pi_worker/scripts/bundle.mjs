// 用 esbuild 把 worker 打成单文件 bundle。
//
// 产物 dist/worker.mjs 供开发态与测试直接以 Node 运行。它与 dist/worker.js 一起构成
// codemode 的运行环境：脚本沙箱入口固定取名 worker.js 并与主 bundle 同目录（pi-codemode
// 用 `new URL('./worker.js', import.meta.url)` 定位它），QuickJS 的 wasm 由
// node_modules/quickjs-wasi 提供。
//
// 图片缩放依赖 photon，它是按 CommonJS 发布的浏览器优先包：wasm 用 `__dirname` 定位
// 同目录的同名文件。bundle 是 ESM，作用域里没有 `__dirname`，缺了它 photon 会加载失败，
// 所有超过内联上限的图片都会被静默降级成文本提示。因此这里补出这两个变量，并把
// photon 的 wasm 复制到 dist 下与 bundle 同目录。
import { build } from 'esbuild';
import { copyFile, mkdir } from 'node:fs/promises';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const require = createRequire(import.meta.url);
// photon 是 pi-coding-agent 的传递依赖，从它自身位置解析，不依赖安装器的扁平提升。
const piRequire = createRequire(import.meta.resolve('@earendil-works/pi-coding-agent'));

/** photon 的 wasm 文件名：与 bundle 同目录、由 `__dirname` 拼接。 */
const PHOTON_WASM = 'photon_rs_bg.wasm';

/**
 * ESM 产物前缀。
 *
 * `require` 供依赖里的 CommonJS 模块动态加载；`__filename` 与 `__dirname` 供按
 * 自身位置定位随包资源的模块（photon 的 wasm）使用。
 */
const banner = {
  js: [
    "import { createRequire as __notemarkCreateRequire } from 'node:module';",
    "import { fileURLToPath as __notemarkFileUrlToPath } from 'node:url';",
    "import { dirname as __notemarkDirname } from 'node:path';",
    'const require = __notemarkCreateRequire(import.meta.url);',
    'const __filename = __notemarkFileUrlToPath(import.meta.url);',
    'const __dirname = __notemarkDirname(__filename);',
  ].join('\n'),
};

await mkdir('dist', { recursive: true });

await build({
  entryPoints: ['src/worker.mjs'],
  bundle: true,
  platform: 'node',
  format: 'esm',
  target: 'node22',
  outfile: 'dist/worker.mjs',
  legalComments: 'none',
  sourcemap: false,
  banner,
});

await copyFile(
  piRequire.resolve('@silvia-odwyer/photon-node/photon_rs_bg.wasm'),
  `dist/${PHOTON_WASM}`,
);

// codemode 的脚本沙箱入口单独成文件：它以 worker thread 方式加载，不能与主 bundle 合并。
// 文件名必须是 worker.js：pi-codemode 默认取与主模块同目录的这个名字。
await build({
  entryPoints: [fileURLToPath(import.meta.resolve('@earendil-works/pi-codemode/worker'))],
  bundle: true,
  platform: 'node',
  format: 'esm',
  target: 'node22',
  outfile: 'dist/worker.js',
  legalComments: 'none',
  sourcemap: false,
  banner,
});
