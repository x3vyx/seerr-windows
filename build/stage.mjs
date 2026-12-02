// Copies a built Seerr checkout into a folder holding only what it needs to run.
//
//   node stage.mjs <seerr checkout> <output folder>
//
// node_modules is where the size is: a plain copy is around 190,000 files, and
// Windows installs slowly by the file, not by the megabyte. So instead of the
// folder, this copies the files that are actually loaded: the ones the compiled
// server reaches (traced here) plus the ones Next.js recorded for each page at
// build time. It is the same tracing Next uses for its standalone output, which
// Seerr cannot use directly because it starts Next from its own server.

import { createRequire } from 'node:module';
import fs from 'node:fs';
import path from 'node:path';

const [source, output] = process.argv.slice(2).map((p) => path.resolve(p));
if (!source || !output) {
  console.error('usage: node stage.mjs <seerr checkout> <output folder>');
  process.exit(2);
}

// Next ships the tracer, so nothing has to be installed for this script.
const { nodeFileTrace } = createRequire(path.join(source, 'package.json'))(
  'next/dist/compiled/@vercel/nft'
);

const toPosix = (p) => p.split(path.sep).join('/');
const inSource = (relative) => path.join(source, relative);

// Turbopack leaves junctions in .next/node_modules, one per package the pages
// load from disk, named with a hash and pointing at the real package. A copy
// in their place would load a second instance of each package, and an installer
// cannot hold a junction, so they are listed in junctions.txt for
// Register-Seerr.ps1 to create again on the target machine.
const junctions = new Map();

function addJunction(relative) {
  const target = path.relative(source, fs.realpathSync(inSource(relative)));
  junctions.set(relative.split('/').join('\\'), target);
}

// Every file under a folder, as paths relative to the checkout.
function walk(folder, skip = () => false, found = []) {
  for (const entry of fs.readdirSync(inSource(folder), { withFileTypes: true })) {
    const relative = `${folder}/${entry.name}`;
    if (skip(relative, entry)) continue;
    if (entry.isSymbolicLink()) addJunction(relative);
    else if (entry.isDirectory()) walk(relative, skip, found);
    else found.push(relative);
  }
  return found;
}

// In .next: cache is rebuilt at runtime and the rest is build output that
// nothing loads in production.
const UNUSED_IN_NEXT = /^\.next\/(cache|dev|diagnostics|standalone|types|trace|trace-build)(\/|$)/;
const isTrace = (relative) => relative.endsWith('.nft.json');

const compiled = walk('dist');
const files = new Set([
  ...compiled,
  ...walk('public'),
  ...walk('.next', (relative) => UNUSED_IN_NEXT.test(relative) || isTrace(relative)),
  // Whole, not traced: Next picks some of its own files by computed name, which
  // no trace can see, and a file missing from here only shows up as a crash.
  ...walk('node_modules/next'),
  ...['package.json', 'seerr-api.yml', 'next.config.js', 'next.config.mjs', 'next.config.ts'].filter(
    (name) => fs.existsSync(inSource(name))
  ),
]);

// Not followed by the trace: config and cypress are fallbacks for running
// without CONFIG_DIRECTORY, which the service always sets, and the rest are
// compilers, by far the largest packages. At runtime Next only wants those to
// read a next.config.ts, so they come back if Seerr returns to one.
const IGNORED = fs.existsSync(inSource('next.config.ts'))
  ? /^(config|cypress)\//
  : /^(config|cypress|node_modules\/(@next\/swc-[^/]+|@swc\/core[^/]*|typescript))\//;

// What the server reaches. Every compiled file is an entry point, not just
// index.js, because TypeORM finds entities and migrations by listing folders.
const trace = await nodeFileTrace(
  compiled.filter((file) => /\.[cm]?js$/.test(file)).map(inSource),
  { base: source, processCwd: source, ignore: (file) => IGNORED.test(toPosix(file)) }
);
for (const file of trace.fileList) files.add(toPosix(file));

// What each page reaches, as recorded by `next build`.
const traces = walk(
  '.next',
  (relative, entry) => UNUSED_IN_NEXT.test(relative) || (entry.isFile() && !isTrace(relative))
);
for (const traceFile of traces) {
  const folder = path.dirname(inSource(traceFile));
  for (const file of JSON.parse(fs.readFileSync(inSource(traceFile), 'utf8')).files) {
    const relative = toPosix(path.relative(source, path.resolve(folder, file)));
    if (relative.startsWith('..')) continue;
    if (fs.lstatSync(inSource(relative), { throwIfNoEntry: false })?.isSymbolicLink()) addJunction(relative);
    else files.add(relative);
  }
}

const UNUSED = /\.(map|d\.ts|d\.mts|d\.cts|md|markdown|flow)$/i;
let count = 0;
let bytes = 0;
fs.rmSync(output, { recursive: true, force: true });
for (const file of [...files].sort()) {
  if (UNUSED.test(file)) continue;
  const stat = fs.statSync(inSource(file), { throwIfNoEntry: false });
  if (!stat?.isFile()) continue;
  const to = path.join(output, file);
  fs.mkdirSync(path.dirname(to), { recursive: true });
  fs.copyFileSync(inSource(file), to);
  count += 1;
  bytes += stat.size;
}

for (const target of junctions.values()) {
  if (!fs.existsSync(path.join(output, target))) {
    throw new Error(`Nothing was staged for junction target ${target}`);
  }
}
fs.writeFileSync(
  path.join(output, 'junctions.txt'),
  [...junctions].map(([link, target]) => `${link}|${target}\r\n`).join('')
);

console.log(`Staged ${count} files, ${(bytes / 1048576).toFixed(1)} MB, ${junctions.size} junctions`);
