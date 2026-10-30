const fs = require('node:fs');
const { WASI } = require('node:wasi');

(async () => {
  const wasi = new WASI({ version: 'preview1', args: [], env: {}, preopens: {} });
  const bytes = fs.readFileSync(process.argv[2]);
  const module = await WebAssembly.compile(bytes);
  const instance = await WebAssembly.instantiate(module, wasi.getImportObject());
  try {
    const rc = wasi.start(instance);
    console.log(`wasi.start rc=${rc}`);
    process.exit(rc);
  } catch (e) {
    if (e && typeof e.code === 'number') {
      console.log(`wasi exit code=${e.code}`);
      process.exit(e.code);
    }
    throw e;
  }
})().catch((e) => { console.error(e); process.exit(99); });
