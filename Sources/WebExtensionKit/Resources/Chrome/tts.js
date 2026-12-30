// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// tts, spoken with macOS speech by ExtensionHostBridge.
if (declared.has('tts')) {
  const ttsEvents = new Map();
  namespace('tts', {
    ...hostEvents('tts', 'onVoicesChanged'),
    EventType: { START: 'start', END: 'end', WORD: 'word', SENTENCE: 'sentence', MARKER: 'marker', INTERRUPTED: 'interrupted', CANCELLED: 'cancelled', ERROR: 'error', PAUSE: 'pause', RESUME: 'resume' },
    VoiceGender: { MALE: 'male', FEMALE: 'female' },
    speak: (utterance, ...rest) => {
      const values = withoutCallback(rest);
      const options = values[0] ?? {};
      const onEvent = typeof options.onEvent === 'function' ? options.onEvent : null;
      const params = {
        utterance: String(utterance ?? ''), enqueue: options.enqueue === true, voiceName: options.voiceName, lang: options.lang,
        rate: options.rate, pitch: options.pitch, volume: options.volume,
      };
      const started = hostCall('tts.speak', params).then(id => {
        onEvent?.({ type: 'start', charIndex: 0 });
        if (onEvent) ttsEvents.set(id, onEvent);
        hostCall('tts.finished', { id }).then(type => {
          ttsEvents.delete(id);
          onEvent?.({ type, charIndex: type === 'end' ? params.utterance.length : undefined });
        }, error => onEvent?.({ type: 'error', errorMessage: error.message }));
      });
      return settle(started.then(() => undefined), callbackOf(rest));
    },
    stop: () => { hostCall('tts.stop').catch(() => {}); },
    pause: () => { hostCall('tts.pause').catch(() => {}); },
    resume: () => { hostCall('tts.resume').catch(() => {}); },
    isSpeaking: host('tts.isSpeaking'),
    getVoices: host('tts.getVoices'),
  });
}
