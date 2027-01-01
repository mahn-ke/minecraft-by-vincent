// Resolves the versions in server.json to download URLs and hashes in server.lock.json.
//   node tools/lock.mjs            write the lock file (fills in empty mod versions)
//   node tools/lock.mjs --update   move every mod to its newest build for the pinned Minecraft version
//   node tools/lock.mjs --check    fail if the lock file does not match server.json
import { createHash } from 'node:crypto';
import { readFile, writeFile } from 'node:fs/promises';

const manifestUrl = new URL('../server.json', import.meta.url);
const lockUrl = new URL('../server.lock.json', import.meta.url);
const mode = process.argv[2] ?? '';
if (!['', '--update', '--check'].includes(mode)) throw new Error(`Unknown option ${mode}`);

const channels = { release: ['release'], beta: ['release', 'beta'], alpha: ['release', 'beta', 'alpha'] };
const manifest = JSON.parse(await readFile(manifestUrl, 'utf8'));

async function get(url) {
  const response = await fetch(url, {
    headers: { 'User-Agent': 'minecraft-server-lock/1.0' },
    signal: AbortSignal.timeout(60_000),
  });
  if (!response.ok) throw new Error(`HTTP ${response.status} for ${url}`);
  return response;
}
const getJson = async (url) => (await get(url)).json();

// For downloads whose publisher offers no checksum: pins what was served when the lock was written.
async function hashed(url, filename) {
  const bytes = Buffer.from(await (await get(url)).arrayBuffer());
  return { url, filename, algorithm: 'SHA256', hash: createHash('sha256').update(bytes).digest('hex') };
}

async function resolveMod(mod) {
  const query = new URLSearchParams({
    game_versions: JSON.stringify([manifest.minecraft]),
    loaders: JSON.stringify(['fabric']),
    include_changelog: 'false',
  });
  const versions = await getJson(`https://api.modrinth.com/v2/project/${mod.slug}/version?${query}`);
  const pick = mode === '--update' || !mod.version
    ? versions.find((v) => channels[mod.channel ?? 'release'].includes(v.version_type))
    : versions.find((v) => v.version_number === mod.version);
  if (!pick) throw new Error(`${mod.slug}: no matching build for Minecraft ${manifest.minecraft}`);
  if (mode === '--check' && !mod.version) throw new Error(`${mod.slug}: version is empty in server.json`);
  const file = pick.files.find((f) => f.primary) ?? pick.files[0];
  if (!/^[\w.+-]+\.jar$/.test(file.filename)) throw new Error(`${mod.slug}: unexpected file name`);
  mod.version = pick.version_number;
  return {
    projectId: pick.project_id,
    requires: pick.dependencies.filter((d) => d.dependency_type === 'required').map((d) => d.project_id),
    locked: { slug: mod.slug, version: mod.version, url: file.url, filename: file.filename, algorithm: 'SHA512', hash: file.hashes.sha512 },
  };
}

async function resolveJava() {
  const release = await getJson(
    `https://api.adoptium.net/v3/assets/release_name/eclipse/${encodeURIComponent(manifest.java)}?architecture=x64&image_type=jre&os=windows`,
  );
  const file = release.binaries[0].package;
  return { url: file.link, filename: file.name, algorithm: 'SHA256', hash: file.checksum };
}

const { loader, installer } = manifest.fabric;
const [java, server, winsw, mods] = await Promise.all([
  resolveJava(),
  hashed(
    `https://meta.fabricmc.net/v2/versions/loader/${manifest.minecraft}/${loader}/${installer}/server/jar`,
    `fabric-server-${manifest.minecraft}-${loader}-${installer}.jar`,
  ),
  hashed(`https://github.com/winsw/winsw/releases/download/${manifest.winsw}/WinSW-x64.exe`, `winsw-${manifest.winsw}.exe`),
  Promise.all(manifest.mods.map(resolveMod)),
]);

const present = new Set(mods.map((m) => m.projectId));
for (const mod of mods) {
  const missing = mod.requires.filter((id) => id && !present.has(id));
  if (missing.length) throw new Error(`${mod.locked.slug} needs https://modrinth.com/project/${missing.join(', ')}`);
}

const lock = `${JSON.stringify({ java, server, winsw, mods: mods.map((m) => m.locked) }, null, 2)}\n`;
if (mode === '--check') {
  if ((await readFile(lockUrl, 'utf8')) !== lock) throw new Error('server.lock.json is stale; run: node tools/lock.mjs');
  console.log('server.lock.json matches server.json');
} else {
  const source = await readFile(manifestUrl, 'utf8');
  let index = 0;
  // Only the versions change, so the manifest keeps its formatting
  const updated = source.replace(/("slug": "[^"]+", "version": ")[^"]*"/g, (_, head) => `${head}${manifest.mods[index++].version}"`);
  if (index !== manifest.mods.length) throw new Error('Each mod in server.json needs "slug" followed by "version" on one line');
  await writeFile(manifestUrl, updated);
  await writeFile(lockUrl, lock);
  for (const mod of manifest.mods) console.log(`${mod.slug} ${mod.version}`);
}
