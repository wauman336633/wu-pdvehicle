(() => {
    const isFiveM = typeof GetParentResourceName === 'function';
    const resName = isFiveM ? GetParentResourceName() : 'wu-pdvehicle';

    const AudioCtx = window.AudioContext || window.webkitAudioContext;
    let ctx = null;
    let suspendTimer = null;

    // filePath -> Promise<AudioBuffer | null>
    const bufferCache = new Map();
    // vehicleKey (string) -> { file, loop, gen, source, filter, panner, gain, targetVol, targetPan, targetCutoff }
    const activeVoices = new Map();

    function resolveAssetUrl(filePath) {
        if (typeof filePath !== 'string' || !filePath) return '';
        if (/^https?:\/\//i.test(filePath)) return filePath;
        const clean = filePath.replace(/^\/+/, '');
        try {
            return new URL(`../${clean}`, window.location.href).href;
        } catch (_) {
            if (isFiveM) {
                return `https://cfx-nui-${resName}/${clean}`;
            }
            return `../${clean}`;
        }
    }

    function ensureContext() {
        if (!AudioCtx) return null;
        if (suspendTimer) {
            clearTimeout(suspendTimer);
            suspendTimer = null;
        }
        if (!ctx) {
            ctx = new AudioCtx();
        }
        if (ctx.state === 'suspended') {
            ctx.resume().catch(() => {});
        }
        return ctx;
    }

    function scheduleSuspendIfIdle() {
        if (!ctx || activeVoices.size > 0) return;
        if (suspendTimer) clearTimeout(suspendTimer);
        suspendTimer = setTimeout(() => {
            suspendTimer = null;
            if (ctx && activeVoices.size === 0 && ctx.state === 'running') {
                ctx.suspend().catch(() => {});
            }
        }, 2000);
    }

    function loadAudioBuffer(filePath) {
        if (bufferCache.has(filePath)) {
            return bufferCache.get(filePath);
        }
        const url = resolveAssetUrl(filePath);
        if (!url) {
            return Promise.resolve(null);
        }

        const promise = fetch(url)
            .then((res) => {
                if (!res.ok) throw new Error(`HTTP ${res.status}`);
                return res.arrayBuffer();
            })
            .then((arr) => {
                const audioCtx = ensureContext();
                if (!audioCtx) return null;
                return audioCtx.decodeAudioData(arr);
            })
            .catch(() => {
                // ファイル差し替え後の再試行ができるよう失敗時はキャッシュに残さない
                bufferCache.delete(filePath);
                return null;
            });

        bufferCache.set(filePath, promise);
        return promise;
    }

    function clamp(val, min, max) {
        const n = Number(val);
        if (!Number.isFinite(n)) return min;
        return Math.max(min, Math.min(max, n));
    }

    function stopVoice(id) {
        const voice = activeVoices.get(id);
        if (!voice) return;
        activeVoices.delete(id);
        voice.stopped = true;

        if (voice.source && voice.gain && ctx) {
            const now = ctx.currentTime;
            try {
                voice.gain.gain.cancelScheduledValues(now);
                voice.gain.gain.setTargetAtTime(0.0001, now, 0.02);
                voice.source.stop(now + 0.08);
            } catch (_) {
                try { voice.source.stop(); } catch (__) {}
            }
            const src = voice.source;
            const flt = voice.filter;
            const pan = voice.panner;
            const gn = voice.gain;
            setTimeout(() => {
                try { src.disconnect(); } catch (_) {}
                try { if (flt) flt.disconnect(); } catch (_) {}
                try { if (pan) pan.disconnect(); } catch (_) {}
                try { gn.disconnect(); } catch (_) {}
            }, 120);
        }

        scheduleSuspendIfIdle();
    }

    function updateVoiceParams(voice, volume, pan, cutoff) {
        voice.targetVol = clamp(volume, 0, 1);
        voice.targetPan = clamp(pan, -1, 1);
        voice.targetCutoff = clamp(cutoff || 16000, 300, 20000);

        if (!ctx || !voice.gain) return;
        const now = ctx.currentTime;
        voice.gain.gain.setTargetAtTime(voice.targetVol, now, 0.035);
        if (voice.panner && voice.panner.pan) {
            voice.panner.pan.setTargetAtTime(voice.targetPan, now, 0.035);
        }
        if (voice.filter && voice.filter.frequency) {
            voice.filter.frequency.setTargetAtTime(voice.targetCutoff, now, 0.045);
        }
    }

    function startOrUpdateVoice(item) {
        const id = String(item.id);
        const file = String(item.file || '');
        if (!file) {
            stopVoice(id);
            return;
        }

        const existing = activeVoices.get(id);
        if (existing && existing.file === file && existing.loop === (item.loop !== false)) {
            updateVoiceParams(existing, item.volume, item.pan, item.cutoff);
            return;
        }

        // トーン・ファイルが変わった場合は旧ボイスを停止
        if (existing) {
            stopVoice(id);
        }

        const audioCtx = ensureContext();
        if (!audioCtx) return;

        const voice = {
            id,
            file,
            loop: item.loop !== false,
            stopped: false,
            source: null,
            filter: null,
            panner: null,
            gain: null,
            targetVol: clamp(item.volume, 0, 1),
            targetPan: clamp(item.pan, -1, 1),
            targetCutoff: clamp(item.cutoff || 16000, 300, 20000),
        };
        activeVoices.set(id, voice);

        loadAudioBuffer(file).then((buffer) => {
            if (!buffer || voice.stopped || activeVoices.get(id) !== voice) return;
            const c = ensureContext();
            if (!c) return;

            const source = c.createBufferSource();
            source.buffer = buffer;
            source.loop = voice.loop;

            const filter = c.createBiquadFilter();
            filter.type = 'lowpass';
            filter.frequency.value = voice.targetCutoff;
            filter.Q.value = 0.7;

            const panner = typeof c.createStereoPanner === 'function' ? c.createStereoPanner() : null;
            if (panner) {
                panner.pan.value = voice.targetPan;
            }

            const gain = c.createGain();
            const now = c.currentTime;
            gain.gain.setValueAtTime(0.0001, now);
            gain.gain.setTargetAtTime(voice.targetVol, now, 0.025);

            source.connect(filter);
            if (panner) {
                filter.connect(panner);
                panner.connect(gain);
            } else {
                filter.connect(gain);
            }
            gain.connect(c.destination);

            source.onended = () => {
                if (!voice.loop && activeVoices.get(id) === voice) {
                    activeVoices.delete(id);
                    scheduleSuspendIfIdle();
                }
            };

            voice.source = source;
            voice.filter = filter;
            voice.panner = panner;
            voice.gain = gain;

            try {
                source.start(now);
            } catch (_) {
                stopVoice(id);
            }
        });
    }

    function stopAllVoices() {
        const ids = Array.from(activeVoices.keys());
        for (let i = 0; i < ids.length; i++) {
            stopVoice(ids[i]);
        }
    }

    window.addEventListener('message', (event) => {
        const msg = event.data;
        if (!msg || !msg.action) return;

        if (msg.action === 'siren_audio_frame') {
            const items = Array.isArray(msg.items) ? msg.items : [];
            const seen = new Set();

            for (let i = 0; i < items.length; i++) {
                const item = items[i];
                if (item && item.id != null) {
                    const id = String(item.id);
                    seen.add(id);
                    startOrUpdateVoice(item);
                }
            }

            for (const id of Array.from(activeVoices.keys())) {
                if (!seen.has(id)) {
                    stopVoice(id);
                }
            }
        } else if (msg.action === 'siren_audio_stop_all') {
            stopAllVoices();
        }
    });
})();
