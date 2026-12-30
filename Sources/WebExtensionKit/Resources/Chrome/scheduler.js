// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// scheduler, TaskController, TaskSignal, TaskPriorityChangeEvent: Chrome's Prioritized Task Scheduling, in windows and
// workers. WebKit has none. Tasks run one per macrotask, highest priority first ('user-blocking', 'user-visible',
// 'background'), in the order they became ready within a priority (kept when a TaskSignal's priority moves a task),
// and a scheduler.yield() continuation runs before other tasks of its priority. postTask honors `delay`, an abort signal, and a TaskSignal's priority as it changes.
// This module runs alone in the page's own world (main-world.js), so it uses nothing from core.js.
if (typeof globalThis.scheduler === 'undefined') {
  const priorities = ['user-blocking', 'user-visible', 'background'];
  const checked = (priority, method) => {
    if (priorities.includes(priority)) return priority;
    throw new TypeError(`Failed to execute '${method}': The provided value '${priority}' is not a valid enum value of type TaskPriority.`);
  };
  // One queue per priority; continuations (from yield) go ahead of tasks.
  const queues = Object.fromEntries(priorities.map(priority => [priority, { continuations: [], tasks: [] }]));
  const channel = new MessageChannel();
  let scheduled = false;
  const next = () => {
    for (const priority of priorities) {
      const queue = queues[priority];
      const task = queue.continuations.shift() ?? queue.tasks.shift();
      if (task) return task;
    }
    return null;
  };
  const schedule = () => {
    if (scheduled) return;
    scheduled = true;
    channel.port2.postMessage(null);
  };
  channel.port1.onmessage = () => {
    scheduled = false;
    const task = next();
    if (priorities.some(priority => queues[priority].continuations.length || queues[priority].tasks.length)) schedule();
    task?.run();
  };
  let sequence = 0;
  const enqueue = (task, kind = 'tasks') => {
    task.queued = kind;
    task.sequence ??= ++sequence;
    const list = queues[task.priority()][kind];
    let index = list.length;
    while (index > 0 && list[index - 1].sequence > task.sequence) index -= 1;
    list.splice(index, 0, task);
    schedule();
  };
  const dequeue = task => {
    if (!task.queued) return;
    // Callers dequeue before a priority changes, so priority() still names the queue the task is in.
    const list = queues[task.priority()][task.queued];
    const index = list.indexOf(task);
    if (index >= 0) list.splice(index, 1);
    task.queued = null;
  };

  // TaskSignal: an AbortSignal with a priority. AbortSignal can't be subclassed, so a TaskController's signal is an
  // AbortSignal given the TaskSignal members, and `instanceof TaskSignal` checks for them.
  const taskSignals = new WeakMap();
  class TaskPriorityChangeEvent extends Event {
    #previousPriority;
    constructor(type, init) {
      super(type, init);
      if (init?.previousPriority === undefined) {
        throw new TypeError("Failed to construct 'TaskPriorityChangeEvent': required member previousPriority is undefined.");
      }
      this.#previousPriority = checked(init.previousPriority, 'TaskPriorityChangeEvent');
    }
    get previousPriority() { return this.#previousPriority; }
  }
  const makeTaskSignal = (signal, priority) => {
    const state = { priority, tasks: new Set(), handler: null };
    taskSignals.set(signal, state);
    Object.defineProperties(signal, {
      priority: { get: () => state.priority, configurable: true },
      onprioritychange: {
        get: () => state.handler,
        set: handler => {
          if (state.handler) signal.removeEventListener('prioritychange', state.handler);
          state.handler = typeof handler === 'function' ? handler : null;
          if (state.handler) signal.addEventListener('prioritychange', state.handler);
        },
        configurable: true,
      },
    });
    return state;
  };
  function TaskSignal() { throw new TypeError('Illegal constructor'); }
  Object.defineProperty(TaskSignal, Symbol.hasInstance, { value: value => taskSignals.has(value) });
  TaskSignal.any = (signals, init = {}) => {
    const signal = AbortSignal.any(signals);
    const source = init.priority;
    const state = makeTaskSignal(signal, source instanceof TaskSignal ? source.priority : checked(source ?? 'user-visible', 'any'));
    if (source instanceof TaskSignal) {
      source.addEventListener('prioritychange', () => setPriority(signal, state, source.priority));
    }
    return signal;
  };
  const setPriority = (signal, state, priority) => {
    if (state.priority === priority) return;
    const previousPriority = state.priority;
    for (const task of state.tasks) dequeue(task);
    state.priority = priority;
    for (const task of state.tasks) enqueue(task);
    signal.dispatchEvent(new TaskPriorityChangeEvent('prioritychange', { previousPriority }));
  };
  class TaskController extends AbortController {
    #changing = false;
    constructor(init = {}) {
      super();
      makeTaskSignal(this.signal, checked(init.priority ?? 'user-visible', 'TaskController'));
    }
    setPriority(priority) {
      checked(priority, 'setPriority');
      if (this.#changing) throw new DOMException("Failed to execute 'setPriority' on 'TaskController': Cannot change the priority while a prioritychange event is being dispatched.", 'NotAllowedError');
      this.#changing = true;
      try { setPriority(this.signal, taskSignals.get(this.signal), priority); } finally { this.#changing = false; }
    }
  }

  class Scheduler {
    postTask(callback, options = {}) {
      if (typeof callback !== 'function') {
        return Promise.reject(new TypeError("Failed to execute 'postTask' on 'Scheduler': parameter 1 is not of type 'Function'."));
      }
      const { signal, delay = 0 } = options;
      let fixed;
      try { fixed = options.priority === undefined ? null : checked(options.priority, 'postTask'); } catch (error) { return Promise.reject(error); }
      if (signal?.aborted) return Promise.reject(signal.reason);
      const state = signal ? taskSignals.get(signal) : null;
      return new Promise((resolve, reject) => {
        const task = {
          queued: null,
          priority: () => fixed ?? state?.priority ?? 'user-visible',
          run() {
            task.queued = null;
            state?.tasks.delete(task);
            signal?.removeEventListener('abort', abort);
            try { resolve(callback()); } catch (error) { reject(error); }
          },
        };
        let timer = null;
        const abort = () => {
          clearTimeout(timer);
          dequeue(task);
          state?.tasks.delete(task);
          reject(signal.reason);
        };
        signal?.addEventListener('abort', abort, { once: true });
        if (!fixed && state) state.tasks.add(task);
        const delayed = Math.max(0, Number(delay) || 0);
        if (delayed > 0) timer = setTimeout(() => enqueue(task), delayed);
        else enqueue(task);
      });
    }

    yield() {
      return new Promise(resolve => enqueue({ queued: null, priority: () => 'user-visible', run: resolve }, 'continuations'));
    }
  }

  const values = { Scheduler, scheduler: new Scheduler(), TaskController, TaskSignal, TaskPriorityChangeEvent };
  for (const [name, value] of Object.entries(values)) {
    Object.defineProperty(globalThis, name, { value, writable: true, configurable: true });
  }
}
