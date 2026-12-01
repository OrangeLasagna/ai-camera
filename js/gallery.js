// Recent shots kept on-device in IndexedDB (last 60).
const DB = 'alpha-camera', STORE = 'shots', KEEP = 60;
let dbp = null;

function db() {
  if (dbp) return dbp;
  dbp = new Promise((res, rej) => {
    const r = indexedDB.open(DB, 1);
    r.onupgradeneeded = () => r.result.createObjectStore(STORE, { keyPath: 'id' });
    r.onsuccess = () => res(r.result);
    r.onerror = () => rej(r.error);
  });
  return dbp;
}

function tx(mode, fn) {
  return db().then((d) => new Promise((res, rej) => {
    const t = d.transaction(STORE, mode);
    const out = fn(t.objectStore(STORE));
    t.oncomplete = () => res(out && out.result !== undefined ? out.result : out);
    t.onerror = () => rej(t.error);
  }));
}

export async function addShot(blob, thumb, meta = {}) {
  const id = Date.now();
  try {
    await tx('readwrite', (s) => s.put({ id, blob, thumb, ...meta }));
    const all = await listShots();
    if (all.length > KEEP) await Promise.all(all.slice(KEEP).map((x) => delShot(x.id)));
  } catch (e) { console.warn('gallery save failed', e); }
  return id;
}

export async function listShots() {
  try {
    const all = await tx('readonly', (s) => s.getAll());
    return (all || []).sort((a, b) => b.id - a.id);
  } catch { return []; }
}

export function delShot(id) { return tx('readwrite', (s) => s.delete(id)).catch(() => {}); }
