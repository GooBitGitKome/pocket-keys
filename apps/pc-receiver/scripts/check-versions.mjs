import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const read = (path) => readFileSync(new URL(path, import.meta.url), 'utf8');
const json = (path) => JSON.parse(read(path));
const cargoVersion = (path) => {
  const match = read(path).match(/^\[package\][\s\S]*?^version\s*=\s*"([^"]+)"/m);
  assert.ok(match, `Missing package version: ${path}`);
  return match[1];
};
const matches = (text, pattern) => [...text.matchAll(pattern)].map((match) => match[1]);

const tauri = json('../src-tauri/tauri.conf.json');
const expected = tauri.version;
const declarations = {
  'core Cargo.toml': cargoVersion('../Cargo.toml'),
  'desktop Cargo.toml': cargoVersion('../src-tauri/Cargo.toml'),
  'UI package.json': json('../package.json').version,
  'UI package-lock.json': json('../package-lock.json').version,
  'UI lock root package': json('../package-lock.json').packages[''].version,
};
const xcode = read('../../../apps/ios/pocket-keys.xcodeproj/project.pbxproj');
const marketing = matches(xcode, /MARKETING_VERSION\s*=\s*([^;]+);/g);
assert.ok(marketing.length > 0, 'Missing iOS marketing version');
for (const [index, version] of marketing.entries()) declarations[`iOS marketing ${index}`] = version;

const swift = read('../../../apps/ios/pocket-keys/Core/VersionInfo.swift');
const protocol = swift.match(/static let protocolVersion\s*=\s*(\d+)/)?.[1];
const specification = swift.match(/static let specificationVersion\s*=\s*"([^"]+)"/)?.[1];
assert.equal(protocol, '2');
assert.equal(specification, '2.7');
const desktop = read('../src-tauri/src/session.rs');
assert.ok(desktop.includes(`"protocol_version":${protocol}`));
assert.ok(desktop.includes(`"specification_version":"${specification}"`));
assert.ok(desktop.includes('"application_version":env!("CARGO_PKG_VERSION")'));

const specDoc = read('../../../docs/specification.md');
assert.ok(specDoc.includes(`app version ${expected}`));
assert.ok(specDoc.includes(`software specification version ${specification}`));
assert.ok(specDoc.includes(`protocol version ${protocol}`));

const checkDeclarations = (values) => {
  const mismatches = Object.entries(values).filter(([, version]) => version !== expected);
  assert.deepEqual(mismatches, [], `Version mismatch against Tauri ${expected}`);
};
checkDeclarations(declarations);
if (process.argv.includes('--self-test')) {
  const altered = { ...declarations, 'core Cargo.toml': '0.0.0' };
  assert.throws(() => checkDeclarations(altered), /Version mismatch/);
}
console.log(`Version declarations agree: ${expected}; specification ${specification}; protocol ${protocol}`);
