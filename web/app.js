(() => {
    const resName = typeof GetParentResourceName === 'function' ? GetParentResourceName() : 'wu-pdvehicle';

    const state = {
        open: false,
        config: null,
        testLights: false,
        hasRecord: false,
        locales: {},
    };

    const $ = (id) => document.getElementById(id);

    const SLIDER_BINDINGS = [
        { id: 'lb-x',      group: 'lb', key: 'x',       limGroup: 'lb', limKey: 'x' },
        { id: 'lb-y',      group: 'lb', key: 'y',       limGroup: 'lb', limKey: 'y' },
        { id: 'lb-z',      group: 'lb', key: 'z',       limGroup: 'lb', limKey: 'z' },
        { id: 'dc-scale',  group: 'dc', key: 'scale',   limGroup: 'dc', limKey: 'scale' },
        { id: 'dc-sideZ',  group: 'dc', key: 'sideZ',   limGroup: 'dc', limKey: 'sideZ' },
        { id: 'dc-sideY',  group: 'dc', key: 'sideY',   limGroup: 'dc', limKey: 'sideY' },
        { id: 'dc-sideOut',group: 'dc', key: 'sideOut', limGroup: 'dc', limKey: 'sideOut' },
        { id: 'dc-hoodZ',  group: 'dc', key: 'hoodZ',   limGroup: 'dc', limKey: 'hoodZ' },
        { id: 'dc-hoodY',  group: 'dc', key: 'hoodY',   limGroup: 'dc', limKey: 'hoodY' },
        { id: 'dc-rearZ',  group: 'dc', key: 'rearZ',   limGroup: 'dc', limKey: 'rearZ' },
        { id: 'dc-rearOut',group: 'dc', key: 'rearOut', limGroup: 'dc', limKey: 'rearOut' },
    ];

    const CHECKBOX_BINDINGS = [
        { id: 'chk-dc-ld', key: 'ld' },
        { id: 'chk-dc-rd', key: 'rd' },
        { id: 'chk-dc-hd', key: 'hd' },
        { id: 'chk-dc-rr', key: 'rr' },
    ];

    function postNui(endpoint, data = {}) {
        return fetch(`https://${resName}/${endpoint}`, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json; charset=UTF-8' },
            body: JSON.stringify(data),
        }).then((r) => r.json()).catch(() => ({ ok: false }));
    }

    function t(key) {
        return (state.locales && state.locales[key]) || key;
    }

    function applyTheme(theme) {
        if (!theme) return;
        const root = document.documentElement;
        if (theme.primaryColor) root.style.setProperty('--primary', theme.primaryColor);
        if (theme.accentColor) root.style.setProperty('--accent', theme.accentColor);
        if (theme.backgroundOpacity) root.style.setProperty('--bg-opacity', theme.backgroundOpacity);
        if (theme.borderRadius) root.style.setProperty('--radius', theme.borderRadius);

        const app = $('app');
        app.classList.remove('pos-left', 'pos-center');
        if (theme.position === 'left') app.classList.add('pos-left');
        else if (theme.position === 'center') app.classList.add('pos-center');
    }

    function applyLocales(locales) {
        state.locales = locales || {};
        document.querySelectorAll('[data-i18n]').forEach((el) => {
            const key = el.getAttribute('data-i18n');
            if (key && state.locales[key]) {
                el.textContent = state.locales[key];
            }
        });
    }

    let previewRaf = 0;
    function schedulePreview() {
        if (previewRaf) return;
        previewRaf = requestAnimationFrame(() => {
            previewRaf = 0;
            if (!state.open || !state.config) return;
            postNui('preview', {
                config: state.config,
                testLights: state.testLights,
            });
        });
    }

    function renderPaintPresets(presets) {
        const container = $('paint-list');
        container.innerHTML = '';
        (presets || []).forEach((p) => {
            const btn = document.createElement('button');
            btn.type = 'button';
            btn.className = 'paint-btn' + (state.config.paint === p.id ? ' active' : '');
            btn.dataset.paintId = p.id;

            const name = document.createElement('span');
            name.className = 'paint-name';
            name.textContent = p.label;

            const desc = document.createElement('span');
            desc.className = 'paint-desc';
            desc.textContent = p.desc;

            btn.appendChild(name);
            btn.appendChild(desc);

            btn.addEventListener('click', () => {
                state.config.paint = p.id;
                container.querySelectorAll('.paint-btn').forEach((b) => {
                    b.classList.toggle('active', b.dataset.paintId === p.id);
                });
                schedulePreview();
            });
            container.appendChild(btn);
        });
    }

    function syncControlsFromConfig(limits) {
        SLIDER_BINDINGS.forEach((b) => {
            const input = $('sl-' + b.id);
            const out = $('val-' + b.id);
            if (!input || !out) return;
            if (limits && limits[b.limGroup] && limits[b.limGroup][b.limKey]) {
                const lim = limits[b.limGroup][b.limKey];
                input.min = String(lim.min);
                input.max = String(lim.max);
            }
            const val = Number(state.config[b.group][b.key] || 0);
            input.value = String(val);
            out.textContent = val.toFixed(2);
        });

        CHECKBOX_BINDINGS.forEach((c) => {
            const el = $(c.id);
            if (el) el.checked = Boolean(state.config.dc[c.key]);
        });

        document.querySelectorAll('[data-decal-color]').forEach((btn) => {
            btn.classList.toggle('active', btn.dataset.decalColor === state.config.dc.color);
        });

        $('btn-test-lights').classList.toggle('active', state.testLights);
    }

    function bindStaticEvents() {
        SLIDER_BINDINGS.forEach((b) => {
            const input = $('sl-' + b.id);
            const out = $('val-' + b.id);
            if (!input || !out) return;
            input.addEventListener('input', () => {
                if (!state.config) return;
                const v = Number(input.value);
                state.config[b.group][b.key] = v;
                out.textContent = v.toFixed(2);
                schedulePreview();
            });
        });

        CHECKBOX_BINDINGS.forEach((c) => {
            const el = $(c.id);
            if (!el) return;
            el.addEventListener('change', () => {
                if (!state.config) return;
                state.config.dc[c.key] = el.checked;
                schedulePreview();
            });
        });

        document.querySelectorAll('[data-decal-color]').forEach((btn) => {
            btn.addEventListener('click', () => {
                if (!state.config) return;
                const color = btn.dataset.decalColor;
                state.config.dc.color = color;
                document.querySelectorAll('[data-decal-color]').forEach((b) => {
                    b.classList.toggle('active', b.dataset.decalColor === color);
                });
                schedulePreview();
            });
        });

        $('btn-test-lights').addEventListener('click', () => {
            state.testLights = !state.testLights;
            $('btn-test-lights').classList.toggle('active', state.testLights);
            schedulePreview();
        });

        $('btn-reset').addEventListener('click', () => {
            if (!state.config) return;
            state.config.lb = { x: 0, y: 0, z: 0 };
            state.config.dc.scale = 1.0;
            state.config.dc.sideZ = 0;
            state.config.dc.sideY = 0;
            state.config.dc.sideOut = 0;
            state.config.dc.hoodZ = 0;
            state.config.dc.hoodY = 0;
            state.config.dc.rearZ = 0;
            state.config.dc.rearOut = 0;
            syncControlsFromConfig(null);
            schedulePreview();
        });

        $('btn-save').addEventListener('click', () => {
            if (!state.config) return;
            postNui('save', { config: state.config });
        });

        $('btn-disable').addEventListener('click', () => {
            postNui('disable', {});
        });

        const closeHandler = () => postNui('close', {});
        $('btn-cancel').addEventListener('click', closeHandler);
        $('btn-close-x').addEventListener('click', closeHandler);

        window.addEventListener('keydown', (e) => {
            if (state.open && e.key === 'Escape') {
                e.preventDefault();
                closeHandler();
            }
        });
    }

    window.addEventListener('message', (event) => {
        const msg = event.data;
        if (!msg || !msg.action) return;

        if (msg.action === 'open') {
            state.open = true;
            state.config = msg.config;
            state.testLights = false;
            state.hasRecord = Boolean(msg.vehicle && msg.vehicle.hasRecord);

            applyTheme(msg.theme);
            applyLocales(msg.locales);

            $('veh-model').textContent = (msg.vehicle && msg.vehicle.model) || '-';
            $('veh-plate').textContent = (msg.vehicle && msg.vehicle.plate) || '--------';

            const badge = $('status-badge');
            badge.classList.toggle('badge-active', state.hasRecord);
            badge.classList.toggle('badge-inactive', !state.hasRecord);
            badge.textContent = state.hasRecord ? t('ui_badge_active') : t('ui_badge_inactive');

            $('btn-disable').classList.toggle('hidden', !state.hasRecord);

            renderPaintPresets(msg.paintPresets);
            syncControlsFromConfig(msg.limits);

            $('app').classList.remove('hidden');
        } else if (msg.action === 'close') {
            state.open = false;
            state.config = null;
            state.testLights = false;
            $('app').classList.add('hidden');
        }
    });

    bindStaticEvents();
})();
