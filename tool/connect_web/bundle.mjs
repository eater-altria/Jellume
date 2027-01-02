import {readFile, writeFile} from 'node:fs/promises';
import {fileURLToPath} from 'node:url';
import {build, version} from 'esbuild';

const root = new URL('./', import.meta.url);
const out = new URL('../../assets/remote/connect-crypto.mjs', root);
const read = path => readFile(new URL(path, root), 'utf8');
const license = (await read('node_modules/@noble/hashes/LICENSE')).trim();
const hashes = JSON.parse(await read('node_modules/@noble/hashes/package.json'));
const result = await build({
  stdin: {
    resolveDir: fileURLToPath(root),
    contents: `export {hkdf} from '@noble/hashes/hkdf.js';
      export {sha256} from '@noble/hashes/sha2.js';`,
  },
  bundle: true,
  write: false,
  minify: true,
  format: 'esm',
  target: 'es2020',
  legalComments: 'none',
});
const credit = `/*! @noble/hashes ${hashes.version} · hkdf, sha256 (esbuild ${version}, ESM, es2020)`;
const expected = `${credit}\n${license}*/\n${result.outputFiles[0].text}`;
if (process.argv.includes('--check')) {
  if (await readFile(out, 'utf8') !== expected) {
    throw new Error('Rebuild offline HKDF with node tool/connect_web/bundle.mjs');
  }
} else {
  await writeFile(out, expected);
}
