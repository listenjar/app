// SQLite's files in a browser, in the origin's file system (OPFS), for
// lib/web/opfs.dart. The page keeps each database whole in memory, where its
// queries run synchronously; each change it makes comes here, in order, and
// is written through a sync access handle, which only a worker may hold
// (https://sqlite.org/wasm/doc/trunk/persistence.md).
//
// A sync access handle locks its file against every other tab, and this
// worker holds one on `lock` from the start: a second tab's finds it taken,
// and that tab says the app is open in another one (index.html) until this
// one lets go (`close`).
//
// The page sends `open` first, then `write`, `truncate`, `delete` and `sync`
// as SQLite makes them. A tab that closes halfway leaves what came before
// some point, in order, which SQLite's journal (also written here, before the
// database) rolls back to the last commit when the database opens again.

const folder = navigator.storage.getDirectory().then(root => root.getDirectoryHandle("sqlite", { create: true }))

/** Each file's handle, by its name in [folder]. */
const handles = new Map()
let lock = null
let closed = false

/** A path, `/support/library.sqlite`, as a name in [folder], and back. */
const nameOf = path => encodeURIComponent(path)
const pathOf = name => decodeURIComponent(name)

async function handle(path) {
  const name = nameOf(path)
  let found = handles.get(name)
  if (!found) {
    const file = await (await folder).getFileHandle(name, { create: true })
    found = await file.createSyncAccessHandle()
    handles.set(name, found)
  }
  return found
}

/** The other tab has [lock]: Chrome and Firefox say so one way, Safari another. */
const taken = error => error?.name === "NoModificationAllowedError" || error?.name === "InvalidStateError"

async function open() {
  const dir = await folder
  try {
    lock = await (await dir.getFileHandle("lock", { create: true })).createSyncAccessHandle()
  } catch (error) {
    if (taken(error)) return { busy: true }
    throw error
  }
  const names = []
  for await (const [name, entry] of dir.entries()) {
    if (entry.kind === "file" && name !== "lock") names.push(name)
  }
  if (names.length === 0) names.push(...(await fromIndexedDb()))
  const files = []
  for (const name of names) {
    const file = await handle(pathOf(name))
    const data = new Uint8Array(file.getSize())
    file.read(data, { at: 0 })
    files.push({ path: pathOf(name), data })
  }
  return { files, transfer: files.map(f => f.data.buffer) }
}

const done = request =>
  new Promise((resolve, reject) => {
    request.onsuccess = () => resolve(request.result)
    request.onerror = () => reject(request.error)
  })

// What the app kept before OPFS: IndexedDB's `listenjar`, laid out as
// package:sqlite3's IndexedDbFileSystem lays it out (a `files` store of
// {name, length}, and a `blocks` store of 4096 bytes each, keyed by [file id,
// offset]). It comes here once, and IndexedDB lets it go. The names written.
async function fromIndexedDb() {
  const db = await new Promise(resolve => {
    const request = indexedDB.open("listenjar")
    // There's none: opening it mustn't make one.
    request.onupgradeneeded = () => request.transaction.abort()
    request.onsuccess = () => resolve(request.result)
    request.onerror = () => resolve(null)
  })
  if (!db) return []
  if (!db.objectStoreNames.contains("files") || !db.objectStoreNames.contains("blocks")) {
    db.close()
    return []
  }
  const tx = db.transaction(["files", "blocks"], "readonly")
  const [files, ids, blocks, keys] = await Promise.all([
    done(tx.objectStore("files").getAll()),
    done(tx.objectStore("files").getAllKeys()),
    done(tx.objectStore("blocks").getAll()),
    done(tx.objectStore("blocks").getAllKeys()),
  ])
  db.close()
  const names = []
  for (const [i, file] of files.entries()) {
    const data = new Uint8Array(file.length)
    for (const [j, [id, offset]] of keys.entries()) {
      if (id !== ids[i] || offset >= file.length) continue
      const block = blocks[j]
      const bytes = new Uint8Array(block instanceof Blob ? await block.arrayBuffer() : block)
      data.set(bytes.subarray(0, Math.min(bytes.length, file.length - offset)), offset)
    }
    const into = await handle(file.name)
    into.truncate(0)
    into.write(data, { at: 0 })
    into.flush()
    names.push(nameOf(file.name))
  }
  await new Promise(resolve => {
    const request = indexedDB.deleteDatabase("listenjar")
    request.onsuccess = request.onerror = request.onblocked = resolve
  })
  return names
}

async function perform(message) {
  switch (message.op) {
    case "open":
      return open()
    case "write":
      ;(await handle(message.path)).write(message.data, { at: message.at })
      return null
    case "truncate":
      ;(await handle(message.path)).truncate(message.size)
      return null
    case "delete": {
      const name = nameOf(message.path)
      handles.get(name)?.close()
      handles.delete(name)
      await (await folder).removeEntry(name).catch(() => {})
      return null
    }
    case "sync":
      handles.get(nameOf(message.path))?.flush()
      return null
    case "flush":
      for (const file of handles.values()) file.flush()
      return {}
    case "close":
      for (const file of handles.values()) {
        file.flush()
        file.close()
      }
      handles.clear()
      lock?.close()
      lock = null
      closed = true
      return {}
  }
  throw new Error(`no such op: ${message.op}`)
}

// One at a time, in the order they came: each waits for the one before.
let queue = Promise.resolve()
onmessage = ({ data: message }) => {
  queue = queue.then(async () => {
    // Let go of for another tab: nothing more is written.
    if (closed) return
    try {
      const answer = await perform(message)
      if (message.id == null) return
      const { transfer = [], ...rest } = answer ?? {}
      postMessage({ id: message.id, ...rest }, transfer)
    } catch (error) {
      postMessage({ id: message.id, failed: `${message.op} ${message.path ?? ""}: ${error?.name}: ${error?.message}` })
    }
  })
}
