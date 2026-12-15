import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, rm, cp, writeFile } from 'node:fs/promises';
import { existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Worker } from 'node:worker_threads';
import { fileURLToPath } from 'node:url';

/**
 * codemode 的运行资源布局回归。
 *
 * 发布形态把 bundle 还原到临时目录执行，QuickJS 的 wasm 与脚本沙箱入口都由
 * `import.meta.url` 定位。启动器（scripts/sea-boot.cjs）因此必须还原出：
 *   <dir>/worker.mjs                          主 bundle
 *   <dir>/worker.js                           脚本沙箱入口（与主 bundle 同目录）
 *   <dir>/node_modules/quickjs-wasi/          wasm 及其 package.json
 * 缺任何一项，codemode 都能注册但第一次调用必然失败。这里按启动器的布局还原一份，
 * 再真正拉起脚本沙箱，确认它不是因为缺资源而失败。
 */
const workerRoot = fileURLToPath(new URL('..', import.meta.url));
const distMain = join(workerRoot, 'dist', 'worker.mjs');
const distSandbox = join(workerRoot, 'dist', 'worker.js');
const bootScript = join(workerRoot, 'scripts', 'sea-boot.cjs');
const seaBuild = join(workerRoot, 'scripts', 'build-sea.mjs');

test('构建脚本与启动器使用同一套资源名', async () => {
  const build = await readFileText(seaBuild);
  const boot = await readFileText(bootScript);
  for (const asset of ['worker.mjs', 'worker.js', 'quickjs.wasm', 'photon_rs_bg.wasm']) {
    assert.ok(build.includes(`'${asset}'`), `build-sea.mjs 缺少资源名 ${asset}`);
    assert.ok(boot.includes(`'${asset}'`), `sea-boot.cjs 缺少资源名 ${asset}`);
  }
});

test('还原目录里的图片缩放能在无模块上下文的环境里加载', async () => {
  if (!existsSync(distMain)) {
    // 未打包时跳过；发布前会先跑 scripts/bundle.mjs。
    return;
  }
  // photon 用 `__dirname` 拼接这个文件名，因此必须与主 bundle 同目录。
  // 真实加载验证由 bundled_image.test.mjs 跑一次带图运行完成。
  assert.ok(
    existsSync(join(workerRoot, 'dist', 'photon_rs_bg.wasm')),
    'dist 目录缺少 photon_rs_bg.wasm：图片会被静默降级成文本提示',
  );
});

test('还原目录里的脚本沙箱能加载到 QuickJS 运行时', async () => {
  if (!existsSync(distMain) || !existsSync(distSandbox)) {
    // 未打包时跳过；发布前会先跑 scripts/bundle.mjs。
    return;
  }
  const wasm = fileURLToPath(await import.meta.resolve('quickjs-wasi/quickjs.wasm'));
  const dir = await mkdtemp(join(tmpdir(), 'notemark-layout-'));
  try {
    await cp(distMain, join(dir, 'worker.mjs'));
    await cp(distSandbox, join(dir, 'worker.js'));
    await mkdir(join(dir, 'node_modules', 'quickjs-wasi'), { recursive: true });
    await cp(wasm, join(dir, 'node_modules', 'quickjs-wasi', 'quickjs.wasm'));
    await writeFile(
      join(dir, 'node_modules', 'quickjs-wasi', 'package.json'),
      JSON.stringify({
        name: 'quickjs-wasi',
        version: '0.0.0-embedded',
        exports: { './quickjs.wasm': './quickjs.wasm' },
      }),
    );
    await writeFile(join(dir, 'package.json'), JSON.stringify({ type: 'module' }));

    // 用一个空脚本启动沙箱：拿到 done/crash 说明 VM 已经起来了；
    // 若报「找不到模块」或「无法加载 QuickJS」就说明资源布局不正确。
    const outcome = await runSandbox(join(dir, 'worker.js'), wasm);
    assert.equal(outcome.started, true, `脚本沙箱未启动：${outcome.message}`);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});

/** 直接以 worker thread 形式启动脚本沙箱，观察第一条消息。 */
function runSandbox(workerPath, wasmPath) {
  return new Promise(resolve => {
    const interrupt = new SharedArrayBuffer(4);
    let settled = false;
    const finish = value => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      void worker.terminate();
      resolve(value);
    };
    const worker = new Worker(workerPath, {
      workerData: {
        // 与 pi-codemode 的 worker 协议一致：脚本、可调工具、注入全局、持久存储。
        code: 'return 1 + 1;',
        tools: [],
        globals: [],
        store: {},
        wasm: readFileSync(wasmPath),
        interrupt,
        memoryLimitBytes: 32 * 1024 * 1024,
      },
    });
    worker.on('message', message => {
      // done 带着脚本结果：能算出来说明 QuickJS 已加载、脚本已执行；crash 说明资源或 VM 有问题。
      if (message?.type === 'done') {
        finish({ started: message.ok === true, message: String(message.error ?? '') });
      } else if (message?.type === 'crash') {
        finish({ started: false, message: String(message.message ?? '') });
      }
    });
    worker.on('error', error => {
      const text = String(error?.message || error);
      finish({ started: false, message: text });
    });
    const timer = setTimeout(() => finish({ started: false, message: '沙箱未在期限内回报' }), 5000);
  });
}

function readFileSync(path) {
  // 用 require 而不是再引一个 fs 命名空间；workerData 需要同步读取。
  return globalThis.process.getBuiltinModule('node:fs').readFileSync(path);
}

async function readFileText(path) {
  const { readFile } = await import('node:fs/promises');
  return readFile(path, 'utf8');
}
