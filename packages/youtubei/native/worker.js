// The YouTube.js engine in a browser: a web worker that runs the same three
// scripts the embedded QuickJS does (host.js, the bundle, bindings.js) on the
// browser's own JavaScript engine, and does for them what engine.dart's
// isolate does natively: runs calls, takes the outbox after each turn, and
// passes on what only the page can answer (fetches, the cache). engine_web.dart
// is the other end.
//
// host.js still puts its own URL, Request, Response and the rest over the
// browser's: the bundle sees the same host everywhere, so it behaves the same.
'use strict';
const native = {
  setTimeout: self.setTimeout.bind(self),
  clearTimeout: self.clearTimeout.bind(self),
  crypto: self.crypto,
};
const encoder = new TextEncoder();
const decoder = new TextDecoder();
// What bridge.c gives host.js.
self.__randomBytes = length => native.crypto.getRandomValues(new Uint8Array(length)).buffer;
self.__utf8Encode = text => encoder.encode(text).buffer;
self.__utf8Decode = (buffer, offset, length) => decoder.decode(new Uint8Array(buffer, offset, length));

let failure = null;
try {
  importScripts('host.js', 'youtubejs.js', 'bindings.js');
} catch (error) {
  failure = String(error?.stack ?? error);
}

const timers = new Map();

// After a turn of JavaScript and every promise job it queued: a task, which
// runs once the microtasks are done.
const turn = new MessageChannel();
let scheduled = false;
const schedule = () => {
  if (scheduled) return;
  scheduled = true;
  turn.port2.postMessage(0);
};
turn.port1.onmessage = () => {
  scheduled = false;
  drain();
};

function drain() {
  const text = self.__takeOutbox();
  if (!text) return;
  for (const message of JSON.parse(text)) {
    switch (message.kind) {
      case 'done':
        self.postMessage({type: 'done', id: message.id, result: message.result});
        break;
      case 'fetch': case 'cacheGet': case 'cacheSet': case 'cacheRemove':
        self.postMessage({type: 'ask', id: message.id, kind: message.kind, fields: message});
        break;
      case 'digest':
        native.crypto.subtle.digest(message.algorithm, Uint8Array.from(atob(message.data), c => c.charCodeAt(0))).then(
          hash => self.__answer({id: message.id}, hash),
          error => self.__answer({id: message.id, error: {message: String(error)}}),
        ).then(schedule);
        break;
      case 'timer':
        timers.set(message.id, native.setTimeout(() => {
          timers.delete(message.id);
          self.__fireTimer({id: message.id});
          schedule();
        }, Math.max(0, message.delay)));
        break;
      case 'clearTimer':
        native.clearTimeout(timers.get(message.id));
        timers.delete(message.id);
        break;
      case 'log':
        self.postMessage({type: 'log', level: message.level, message: message.message});
        break;
    }
  }
}

self.onmessage = ({data}) => {
  switch (data.type) {
    case 'invoke':
      try {
        // In the global scope, where the three scripts' names are.
        (0, eval)(`__invoke(${data.id}, (${data.expression}), ${data.args})`);
      } catch (error) {
        self.postMessage({type: 'done', id: data.id, result: JSON.stringify({id: data.id, error: {message: String(error)}})});
      }
      break;
    case 'answer':
      self.__answer(JSON.parse(data.json), data.bytes ?? undefined);
      break;
    case 'close':
      for (const timer of timers.values()) native.clearTimeout(timer);
      self.close();
      return;
  }
  schedule();
};

self.postMessage(failure === null ? {type: 'ready'} : {type: 'loadFailed', message: failure});
if (failure === null) schedule();
