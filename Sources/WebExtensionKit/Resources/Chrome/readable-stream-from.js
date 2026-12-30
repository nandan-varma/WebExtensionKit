// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// ReadableStream.from(iterable): Chrome has it in every context; WebKit before macOS 27 doesn't. It follows the
// Streams spec (ReadableStreamFromIterable): the stream pulls one value at a time from the async iterator, or from the
// sync iterator with its values awaited, and cancelling the stream calls the iterator's return().
// This module runs alone in the page's own world (main-world.js), so it uses nothing from core.js.
if (typeof ReadableStream === 'function' && typeof ReadableStream.from !== 'function') {
  const notAnObject = what => new TypeError(`ReadableStream.from: the iterator's ${what} result is not an object.`);
  const asyncIterator = iterable => {
    if (iterable === null || iterable === undefined) throw new TypeError('ReadableStream.from: the argument is not iterable.');
    const asyncMethod = iterable[Symbol.asyncIterator];
    if (asyncMethod !== undefined && asyncMethod !== null) {
      if (typeof asyncMethod !== 'function') throw new TypeError('ReadableStream.from: Symbol.asyncIterator is not a function.');
      const iterator = asyncMethod.call(iterable);
      if (Object(iterator) !== iterator) throw new TypeError('ReadableStream.from: the async iterator is not an object.');
      return iterator;
    }
    const method = iterable[Symbol.iterator];
    if (typeof method !== 'function') throw new TypeError('ReadableStream.from: the argument is not iterable.');
    const iterator = method.call(iterable);
    if (Object(iterator) !== iterator) throw new TypeError('ReadableStream.from: the iterator is not an object.');
    const next = iterator.next;
    const settled = async result => {
      if (Object(result) !== result) throw notAnObject('next()');
      return { done: Boolean(result.done), value: await result.value };
    };
    return {
      next: async () => settled(next.call(iterator)),
      return: async value => {
        const method = iterator.return;
        if (method === undefined || method === null) return { done: true, value };
        const result = method.call(iterator, value);
        if (Object(result) !== result) throw notAnObject('return()');
        return { done: Boolean(result.done), value: await result.value };
      },
    };
  };
  const from = iterable => {
    const iterator = asyncIterator(iterable);
    const next = iterator.next;
    return new ReadableStream({
      async pull(controller) {
        const result = await next.call(iterator);
        if (Object(result) !== result) throw notAnObject('next()');
        if (result.done) controller.close();
        else controller.enqueue(result.value);
      },
      async cancel(reason) {
        const method = iterator.return;
        if (method === undefined || method === null) return;
        const result = await method.call(iterator, reason);
        if (Object(result) !== result) throw notAnObject('return()');
      },
    }, { highWaterMark: 0 });
  };
  Object.defineProperty(ReadableStream, 'from', {
    value: { from(iterable) { return from(iterable); } }.from,
    writable: true, enumerable: false, configurable: true,
  });
}
