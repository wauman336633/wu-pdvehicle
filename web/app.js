(() => {
    const resName = typeof GetParentResourceName === 'function' ? GetParentResourceName() : 'wu-pdvehicle';

    const state = {
        open: false,
        role: 'police',
        roles: [],
        config: null,
        defaults: { dcScale: 1.0 },
        testLights: false,
        hasRecord: false,
        locales: {},
    };

    const $ = (id) => document.getElementById(id);

    const SLIDER_BINDINGS = [
        { id: 'lb-x',        group: 'lb', key: 'x',         limGroup: 'lb', limKey: 'x' },
        { id: 'lb-y',        group: 'lb', key: 'y',         limGroup: 'lb', limKey: 'y' },
        { id: 'lb-z',        group: 'lb', key: 'z',         limGroup: 'lb', limKey: 'z' },
        { id: 'lb-pitch',    group: 'lb', key: 'pitch',     limGroup: 'lb', limKey: 'pitch',     unit: 'deg' },
        { id: 'lb-roll',     group: 'lb', key: 'roll',      limGroup: 'lb', limKey: 'roll',      unit: 'deg' },
        { id: 'lb-yaw',      group: 'lb', key: 'yaw',       limGroup: 'lb', limKey: 'yaw',       unit: 'deg' },
        { id: 'dc-scale',    group: 'dc', key: 'scale',     limGroup: 'dc', limKey: 'scale' },
        { id: 'dc-sideZ',    group: 'dc', key: 'sideZ',     limGroup: 'dc', limKey: 'sideZ' },
        { id: 'dc-sideY',    group: 'dc', key: 'sideY',     limGroup: 'dc', limKey: 'sideY' },
        { id: 'dc-sideOut',  group: 'dc', key: 'sideOut',   limGroup: 'dc', limKey: 'sideOut' },
        { id: 'dc-sideTilt', group: 'dc', key: 'sideTilt',  limGroup: 'dc', limKey: 'sideTilt',  unit: 'deg' },
        { id: 'dc-sideRoll', group: 'dc', key: 'sideRoll',  limGroup: 'dc', limKey: 'sideRoll',  unit: 'deg' },
        { id: 'dc-sideYaw',  group: 'dc', key: 'sideYaw',   limGroup: 'dc', limKey: 'sideYaw',   unit: 'deg' },
        { id: 'dc-hoodZ',    group: 'dc', key: 'hoodZ',     limGroup: 'dc', limKey: 'hoodZ' },
        { id: 'dc-hoodY',    group: 'dc', key: 'hoodY',     limGroup: 'dc', limKey: 'hoodY' },
        { id: 'dc-hoodPitch',group: 'dc', key: 'hoodPitch', limGroup: 'dc', limKey: 'hoodPitch', unit: 'deg' },
        { id: 'dc-hoodYaw',  group: 'dc', key: 'hoodYaw',   limGroup: 'dc', limKey: 'hoodYaw',   unit: 'deg' },
        { id: 'dc-rearZ',    group: 'dc', key: 'rearZ',     limGroup: 'dc', limKey: 'rearZ' },
        { id: 'dc-rearOut',  group: 'dc', key: 'rearOut',   limGroup: 'dc', limKey: 'rearOut' },
        { id: 'dc-rearPitch',group: 'dc', key: 'rearPitch', limGroup: 'dc', limKey: 'rearPitch', unit: 'deg' },
        { id: 'dc-rearRoll', group: 'dc', key: 'rearRoll',  limGroup: 'dc', limKey: 'rearRoll',  unit: 'deg' },
    ];

    function formatSliderValue(val, unit) {
        if (unit === 'deg') {
            return Math.round(val) + '°';
        }
        return val.toFixed(2);
    }

    function getSliderDefaultValue(b) {
        if (b.id === 'dc-scale') {
            return Number(state.defaults && state.defaults.dcScale) || 1.0;
        }
        return 0;
    }

    function updateSliderOutputUI(b, out, val) {
        const defVal = getSliderDefaultValue(b);
        const modified = Math.abs(val - defVal) > 1e-4;
        out.textContent = formatSliderValue(val, b.unit);
        out.classList.toggle('is-modified', modified);
        out.title = t('ui_slider_reset_tip');
    }

    function getSnapThreshold(b, input) {
        const min = Number(input.min);
        const max = Number(input.max);
        if (!Number.isFinite(min) || !Number.isFinite(max) || max <= min) return 0;
        const span = max - min;
        if (b.unit === 'deg') {
            return span >= 300 ? 4 : 2;
        }
        const step = Number(input.step) || 0.01;
        // ステップ数が多いスライダーのみ、ごく狭い中央デッドゾーンで吸着（矢印キー時は非適用）
        if (span / step < 60) return 0;
        return Math.min(0.03, Math.max(step * 1.5, span * 0.02));
    }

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

    function getActiveRoleMeta() {
        return state.roles.find((r) => r.id === state.role) || state.roles[0] || null;
    }

    function renderRoleSwitcher() {
        const section = $('role-section');
        const container = $('role-list');
        if (!section || !container) return;

        container.innerHTML = '';
        if (!state.roles || state.roles.length <= 1) {
            section.classList.add('hidden');
            return;
        }

        section.classList.remove('hidden');
        state.roles.forEach((r) => {
            const btn = document.createElement('button');
            btn.type = 'button';
            btn.className = 'role-btn' + (r.id === state.role ? ' active' : '');
            btn.dataset.roleId = r.id;

            const dot = document.createElement('span');
            dot.className = 'role-dot';
            dot.style.background = r.themePrimary || 'var(--primary)';

            const lbl = document.createElement('span');
            lbl.textContent = r.label || r.id;

            btn.appendChild(dot);
            btn.appendChild(lbl);

            btn.addEventListener('click', () => {
                if (state.role === r.id) return;
                switchRole(r.id);
            });
            container.appendChild(btn);
        });
    }

    function renderDecalColors(colors) {
        const container = $('decal-color-list');
        if (!container) return;
        container.innerHTML = '';

        (colors || []).forEach((c) => {
            const btn = document.createElement('button');
            btn.type = 'button';
            btn.className = 'seg-btn' + (state.config && state.config.dc.color === c.id ? ' active' : '');
            btn.dataset.decalColor = c.id;
            btn.textContent = c.label || c.id;

            btn.addEventListener('click', () => {
                if (!state.config) return;
                state.config.dc.color = c.id;
                container.querySelectorAll('.seg-btn').forEach((b) => {
                    b.classList.toggle('active', b.dataset.decalColor === c.id);
                });
                schedulePreview();
            });
            container.appendChild(btn);
        });
    }

    function applyRoleUI() {
        const roleMeta = getActiveRoleMeta();
        if (!roleMeta) return;

        const panel = $('panel-root');
        if (panel) {
            panel.classList.toggle('role-ems', roleMeta.id === 'ems');
            if (roleMeta.themePrimary) {
                panel.style.setProperty('--primary', roleMeta.themePrimary);
            }
        }

        const ledLeft = $('led-left');
        const ledRight = $('led-right');
        if (ledLeft && roleMeta.ledLeft) ledLeft.style.background = roleMeta.ledLeft;
        if (ledRight && roleMeta.ledRight) ledRight.style.background = roleMeta.ledRight;

        const titleEl = $('ui-title');
        if (titleEl && roleMeta.title) titleEl.textContent = roleMeta.title;

        const subtitleEl = $('ui-subtitle');
        if (subtitleEl && roleMeta.subtitle) subtitleEl.textContent = roleMeta.subtitle;

        const decalsEl = $('ui-section-decals');
        if (decalsEl && roleMeta.decalSection) decalsEl.textContent = roleMeta.decalSection;

        const disableEl = $('btn-disable');
        if (disableEl && roleMeta.disableBtn) disableEl.textContent = roleMeta.disableBtn;

        const badge = $('status-badge');
        if (badge) {
            badge.classList.toggle('badge-active', state.hasRecord);
            badge.classList.toggle('badge-inactive', !state.hasRecord);
            badge.textContent = state.hasRecord
                ? (roleMeta.badgeActive || t('ui_badge_active'))
                : t('ui_badge_inactive');
        }

        const roleList = $('role-list');
        if (roleList) {
            roleList.querySelectorAll('.role-btn').forEach((b) => {
                b.classList.toggle('active', b.dataset.roleId === roleMeta.id);
            });
        }

        renderPaintPresets(roleMeta.paintPresets || []);
        renderDecalColors(roleMeta.decalColors || []);
    }

    function switchRole(nextRoleId) {
        if (!state.config) return;
        const nextMeta = state.roles.find((r) => r.id === nextRoleId);
        if (!nextMeta) return;

        state.role = nextMeta.id;
        state.config.role = nextMeta.id;

        const validColors = (nextMeta.decalColors || []).map((c) => c.id);
        if (validColors.length > 0 && !validColors.includes(state.config.dc.color)) {
            state.config.dc.color = validColors[0];
        }

        const validPaints = (nextMeta.paintPresets || []).map((p) => p.id);
        if (validPaints.length > 0 && !validPaints.includes(state.config.paint)) {
            state.config.paint = validPaints.includes('original') ? 'original' : validPaints[0];
        }

        applyRoleUI();
        schedulePreview();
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

    function syncLightbarStyleUI() {
        const style = (state.config && state.config.lb && state.config.lb.style) || 'standard';
        document.querySelectorAll('[data-lb-style]').forEach((btn) => {
            btn.classList.toggle('active', btn.dataset.lbStyle === style);
        });
        const isNone = style === 'none';
        const sliders = $('lb-sliders');
        const angleTune = $('lb-angle-tune');
        const note = $('lb-none-note');
        if (sliders) sliders.classList.toggle('hidden', isNone);
        if (angleTune) angleTune.classList.toggle('hidden', isNone);
        if (note) note.classList.toggle('hidden', !isNone);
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
            const min = Number(input.min);
            const max = Number(input.max);
            const defVal = getSliderDefaultValue(b);
            const wrap = input.parentElement;
            if (wrap && wrap.classList.contains('slider-track-wrap') && Number.isFinite(min) && Number.isFinite(max) && max > min) {
                const pct = Math.max(0, Math.min(100, ((defVal - min) / (max - min)) * 100));
                wrap.style.setProperty('--zero-pct', pct.toFixed(2) + '%');
            }
            const val = Number(state.config[b.group][b.key] || 0);
            input.value = String(val);
            updateSliderOutputUI(b, out, val);
        });

        CHECKBOX_BINDINGS.forEach((c) => {
            const el = $(c.id);
            if (el) el.checked = Boolean(state.config.dc[c.key]);
        });

        document.querySelectorAll('[data-decal-color]').forEach((btn) => {
            btn.classList.toggle('active', btn.dataset.decalColor === state.config.dc.color);
        });

        syncLightbarStyleUI();
        $('btn-test-lights').classList.toggle('active', state.testLights);
    }

    function bindStaticEvents() {
        SLIDER_BINDINGS.forEach((b) => {
            const input = $('sl-' + b.id);
            const out = $('val-' + b.id);
            if (!input || !out) return;

            // 中央（基準値）マーカー用のラッパーを自動生成
            if (input.parentElement && !input.parentElement.classList.contains('slider-track-wrap')) {
                const wrap = document.createElement('span');
                wrap.className = 'slider-track-wrap';
                const mark = document.createElement('span');
                mark.className = 'slider-zero-mark';
                input.parentElement.insertBefore(wrap, input);
                wrap.appendChild(mark);
                wrap.appendChild(input);
            }

            let isPointerDragging = false;
            const endDrag = () => { isPointerDragging = false; };
            input.addEventListener('pointerdown', () => {
                isPointerDragging = true;
                window.addEventListener('pointerup', endDrag, { once: true });
                window.addEventListener('pointercancel', endDrag, { once: true });
            });
            input.addEventListener('blur', endDrag);

            const resetSingle = () => {
                if (!state.config) return;
                const defVal = getSliderDefaultValue(b);
                state.config[b.group][b.key] = defVal;
                input.value = String(defVal);
                updateSliderOutputUI(b, out, defVal);
                schedulePreview();
            };

            input.addEventListener('input', () => {
                if (!state.config) return;
                let v = Number(input.value);
                if (isPointerDragging) {
                    const defVal = getSliderDefaultValue(b);
                    const thresh = getSnapThreshold(b, input);
                    if (thresh > 0 && Math.abs(v - defVal) <= thresh) {
                        v = defVal;
                        input.value = String(v);
                    }
                }
                state.config[b.group][b.key] = v;
                updateSliderOutputUI(b, out, v);
                schedulePreview();
            });

            // スライダーのダブルクリック or 数値クリックでその項目だけ基準値へ一発リセット
            input.addEventListener('dblclick', (e) => {
                e.preventDefault();
                resetSingle();
            });
            out.addEventListener('click', (e) => {
                e.preventDefault();
                resetSingle();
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

        document.querySelectorAll('[data-lb-style]').forEach((btn) => {
            btn.addEventListener('click', () => {
                if (!state.config || !state.config.lb) return;
                const nextStyle = btn.dataset.lbStyle;
                if (state.config.lb.style === nextStyle) return;
                state.config.lb.style = nextStyle;
                syncLightbarStyleUI();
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
            const currentStyle = (state.config.lb && state.config.lb.style) || 'standard';
            state.config.lb = { style: currentStyle, x: 0, y: 0, z: 0, pitch: 0, roll: 0, yaw: 0 };
            state.config.dc.scale = Number(state.defaults && state.defaults.dcScale) || 1.0;
            state.config.dc.sideZ = 0;
            state.config.dc.sideY = 0;
            state.config.dc.sideOut = 0;
            state.config.dc.sideTilt = 0;
            state.config.dc.sideRoll = 0;
            state.config.dc.sideYaw = 0;
            state.config.dc.hoodZ = 0;
            state.config.dc.hoodY = 0;
            state.config.dc.hoodPitch = 0;
            state.config.dc.hoodYaw = 0;
            state.config.dc.rearZ = 0;
            state.config.dc.rearOut = 0;
            state.config.dc.rearPitch = 0;
            state.config.dc.rearRoll = 0;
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
            state.roles = Array.isArray(msg.roles) ? msg.roles : [];
            state.role = msg.role || (state.roles[0] && state.roles[0].id) || 'police';
            state.config = msg.config;
            state.defaults = {
                dcScale: (msg.defaults && Number(msg.defaults.dcScale)) || 1.0,
            };
            state.testLights = false;
            state.hasRecord = Boolean(msg.vehicle && msg.vehicle.hasRecord);

            applyTheme(msg.theme);
            applyLocales(msg.locales);

            $('veh-model').textContent = (msg.vehicle && msg.vehicle.model) || '-';
            $('veh-plate').textContent = (msg.vehicle && msg.vehicle.plate) || '--------';
            $('btn-disable').classList.toggle('hidden', !state.hasRecord);

            renderRoleSwitcher();
            applyRoleUI();
            syncControlsFromConfig(msg.limits);

            $('app').classList.remove('hidden');
        } else if (msg.action === 'close') {
            state.open = false;
            state.roles = [];
            state.config = null;
            state.testLights = false;
            $('app').classList.add('hidden');
        }
    });

    bindStaticEvents();
})();
