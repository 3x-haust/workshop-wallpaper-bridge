// What scripts see of a scene: layers, effects, materials, animations and cameras. Written from the public
// SceneScript interface, not engine source. Everything a script changes is noted here and told to the host.
(function (math, world, host) {
    'use strict';
    const {Vec2, Vec3, Vec4, Mat3, Mat4} = math, degree = 180 / Math.PI;
    const isVector = v => v instanceof Vec2 || v instanceof Vec3 || v instanceof Vec4;
    const kinds = {v2: Vec2, v3: Vec3, v4: Vec4};
    /// A value as its property keeps it; `old` stays where a calculation went wrong.
    function read(type, value, old) {
        if (value === undefined || value === null) return old;
        const Kind = kinds[type];
        if (Kind) {
            const v = Array.isArray(value) ? new Kind(...value) : new Kind(value);
            return v.isFinite() ? v : old;
        }
        if (type === 'n') {
            const n = typeof value === 'string' ? parseFloat(value) : typeof value === 'boolean' ? +value : value;
            return typeof n === 'number' && Number.isFinite(n) ? n : old;
        }
        if (type === 'i') { const n = read('n', value); return n === undefined ? old : Math.trunc(n); }
        if (type === 'b') return typeof value === 'string' ? value === 'true' || value === '1' : !!value;
        return String(value).slice(0, 65536);
    }
    /// A value a script gives a property: only its own kind is taken, anything else leaves the property as it is.
    function take([type, , choices], value) {
        if (value === undefined || value === null) return undefined;
        const Kind = kinds[type];
        if (Kind) {
            if (typeof value === 'number') return new Kind(value);
            const axes = type === 'v2' ? 'xy' : type === 'v3' ? 'xyz' : 'xyzw';
            return typeof value === 'object' && [...axes].every(axis => typeof value[axis] === 'number') ? new Kind(value) : undefined;
        }
        if (type === 'n') return typeof value === 'number' ? value : undefined;
        if (type === 'i') return typeof value === 'number' ? Math.trunc(value) || 0 : undefined;
        if (type === 'b') return typeof value === 'boolean' ? value : undefined;
        if (choices) return choices.includes(value) ? value : choices[0];
        return String(value).slice(0, 65536);
    }
    const typeOf = v => typeof v === 'number' ? 'n' : typeof v === 'boolean' ? 'b' : Array.isArray(v) ? 'v' + v.length : v instanceof Vec2 ? 'v2' : v instanceof Vec3 ? 'v3' : v instanceof Vec4 ? 'v4' : 's';
    // What is no number any more cannot be told; it moves things out of sight instead.
    const finite = (v, other) => Number.isFinite(v) ? v : Number.isNaN(v) ? other : Math.sign(v) * 1e30;
    const plain = v => isVector(v) ? Object.values(v).map(n => finite(n, 1e30)) : typeof v === 'number' ? finite(v, 0) : v;
    const copy = v => isVector(v) ? v.copy() : v;

    // MARK: Records: one for everything that has properties, with what scripts changed since the last answer.
    const records = new WeakMap(), of = api => records.get(api);
    function record(id, types, given, extra) {
        const r = Object.assign({id, types, values: {}, dirty: new Set(), players: new Map(), written: new Set(), isAlive: true}, extra);
        for (const key in types) r.values[key] = read(types[key][0], given?.[key], copy(types[key][1]));
        return r;
    }
    function get(r, key) {
        const player = r.players.get(key);
        return (r.written.has(key) ? undefined : player?.value?.()) ?? copy(r.values[key]);
    }
    /// `isTold`: the host's own words, which come as the scene file writes them.
    function set(r, key, value, isTold) {
        const next = isTold ? read(r.types[key][0], value) : take(r.types[key], value);
        if (next === undefined) return;
        r.values[key] = next;
        if (r.players.get(key)?.value) r.written.add(key);
        r.dirty.add(key);
    }
    /// A running animation takes its property back from a script that wrote to it once.
    function refresh(r) {
        for (const key of r.written) if (r.players.get(key).api.isPlaying()) { r.written.delete(key); r.dirty.delete(key); (r.dropped ??= []).push(key); }
    }
    function changes(r) {
        if (!r.dirty.size && !r.dropped) return null;
        const values = {};
        for (const key of r.dropped || []) values[key] = null;
        for (const key of r.dirty) values[key] = plain(r.values[key]);
        r.dirty.clear(); r.dropped = undefined;
        return {id: r.id, values};
    }
    function tell(r, key, value) { r.values[key] = value; r.dirty.add(key); }
    function accessors(target, types) {
        for (const key in types) Object.defineProperty(target, key, {configurable: true, enumerable: true,
            get() { return get(of(this), key); }, set(value) { set(of(this), key, value); }});
    }

    // MARK: Animations
    /// A curve at a whole frame; a key is [frame, value, bend after it, lead before it, holds the one before].
    function sample(keys, at) {
        if (!keys.length) return 0;
        const first = keys[0], last = keys[keys.length - 1];
        if (at <= first[0]) return first[1];
        if (at >= last[0]) return last[1];
        const index = keys.findIndex(k => k[0] > at), a = keys[index - 1], b = keys[index], share = 1 / (b[0] - a[0]), part = (at - a[0]) * share, way = b[1] - a[1];
        if (b[4] || part === 0) return a[1];
        const front = a[2] || [0, 0], back = b[3] || [0, 0], x1 = front[0] * 0.5, x2 = 1 + back[0] * 0.5, y1 = a[1] + front[1], y2 = b[1] + back[1];
        if (!(front[0] || front[1] || back[0] || back[1]) || y1 === a[1] + way * x1 && y2 === a[1] + way * x2) return a[1] + way * part;
        const close = Math.max(1.1920929e-7, share * 0.01);
        let low = 0, high = 1, t = part;
        for (let i = 0; i < 24; i++) {
            const u = 1 - t, off = 3 * u * u * t * x1 + 3 * u * t * t * x2 + t * t * t - part;
            if (Math.abs(off) <= close) break;
            if (off >= 0) high = t; else low = t;
            let better = (low + high) / 2;
            const slope = 3 * u * u * x1 + 6 * u * t * (x2 - x1) + 3 * t * t * (1 - x2);
            if (Math.abs(slope) > 1.1920929e-7) { const guess = t - off / slope; if (guess > low && guess < high) better = guess; }
            if (better === t) break;
            t = better;
        }
        const u = 1 - t;
        return u * u * u * a[1] + 3 * u * u * t * y1 + 3 * u * t * t * y2 + t * t * t * b[1];
    }
    /// The names on frames that a clock comes past: where it starts counts, where it stops only at the end of a round.
    function passed(events, from, to, {single, mirror, length, isClip}) {
        const found = [], back = to < from, by = mirror ? length * 2 : length;
        for (const [index, e] of events.entries()) {
            const at = Math.min(e.at, length);
            for (const place of mirror && at > 0 && at < length ? [at, by - at] : [at]) {
                if (single) {
                    if (back ? place <= from && place > to || place <= 0 && to <= 0 && from > 0 : place >= from && place < to || place >= length && to >= length && from < length) found.push([place, index, e]);
                    continue;
                }
                for (let turn = Math.floor((Math.min(from, to) - place) / by), last = Math.ceil((Math.max(from, to) - place) / by); turn <= last && found.length < 256; turn++) {
                    const t = place + turn * by;
                    // The end of a round that never was does not count.
                    if (!isClip && !back && t <= 0 && place > 0) continue;
                    if (back ? t <= from && t > to : t >= from && t < to) found.push([t, index, e]);
                }
            }
        }
        return found.sort((a, b) => (back ? b[0] - a[0] : a[0] - b[0]) || a[1] - b[1]).map(item => item[2]);
    }
    const named = (events, frames, length) => (events || []).slice(0, 256).map(e => ({name: String(e.name ?? ''), frame: e.frame, at: e.frame / frames * length}));
    const secondsOf = info => Math.max(1e-6, info.duration || Math.max(1, info.frames || 1) / (info.fps || 30));
    /// What curves make of a property at a share of the way.
    function traced(info, share) {
        const frames = Math.max(1, info.frames || 1), Kind = [, , Vec2, Vec3, Vec4][info.curves.length], unit = info.unit || 1;
        const at = Math.max(0, Math.min(frames, share * frames)), whole = Math.min(Math.floor(at), frames - 1), part = at - whole;
        const list = info.curves.map(keys => (sample(keys, whole) * (1 - part) + (part ? sample(keys, whole + 1) * part : 0)) * unit);
        return Kind ? new Kind(...list) : list[0];
    }

    /// The clocks of the whole scene by their number: all that run on one start, stop and jump together.
    const clocks = new Map();
    function clockOf(info) {
        if (!clocks.has(info.clock)) clocks.set(info.clock, player({isClock: true, frames: info.frames, duration: info.duration, fps: info.fps, mode: info.mode, rate: info.rate, paused: info.paused, start: info.start, since: 0}, () => {}));
        return clocks.get(info.clock);
    }
    function follower(info, told) {
        const clock = clockOf(info), base = clock.api, frames = base.frameCount, length = clock.length, events = named(info.events, frames, length);
        let rate = 1, sent, shown;
        const api = {play: base.play, pause: base.pause, stop: base.stop, isPlaying: base.isPlaying, getFrame: () => clock.place() / length * frames,
            setFrame: n => { if (Number.isFinite(Number(n))) base.setFrame(Math.max(0, Math.min(frames, Number(n)))); }};
        // Its own speed is remembered, but the clock does not listen to it.
        Object.defineProperties(api, {rate: {enumerable: true, get: () => rate, set: v => { rate = read('n', v, rate); }},
            frameCount: {enumerable: true, value: frames}, duration: {enumerable: true, value: length}, fps: {enumerable: true, value: base.fps}});
        if (info.name !== undefined) { Object.defineProperty(api, 'name', {enumerable: true, value: info.name}); api.getAnimation = () => null; }
        return {
            api, ended: [], isSingle: clock.isSingle, position: clock.position, length, place: clock.place, isShared: true, isAtEnd: clock.isAtEnd, release() {}, value: () => copy(shown),
            step() {
                if (info.curves) {
                    if (clock.isTouched()) { const t = clock.place() / length * frames; if (t !== sent) { sent = t; told(t); } }
                    shown = traced(info, clock.place() / length);
                }
                const {from, to} = clock.span();
                return events.length && from !== to ? passed(events, from, to, clock.shape) : [];
            }
        };
    }

    /// Something that plays by itself until a script takes it over; from then on its time is told to the host.
    function player(info, told, leader) {
        if (info.clock) return follower(info, told);
        const frames = Math.max(1, info.frames || 1), length = secondsOf(info), single = info.mode === 'single', mirror = info.mode === 'mirror', daily = info.mode === 'timeofday';
        const now = () => world.frame.time || 0, rest = (value, by) => { const left = value % by; return left < 0 ? left + by : left; };
        let rate = info.rate ?? 1, playing = !info.paused, offset = info.start || 0, started = info.since ?? now(), touched = false, sent, seen = info.isClip ? -1e-9 : offset, spanned, span_ = {from: 0, to: 0};
        // A place that a script chose counts as it is until the clock moves on.
        let chosen;
        const moved = () => playing ? (now() - started) * rate : 0;
        /// How far it is, counting every round.
        const raw = () => daily ? (world.frame.timeOfDay || 0) * length : single ? Math.max(0, Math.min(offset + moved(), length)) : offset + moved();
        const position = () => {
            if (daily) return raw();
            const t = offset + moved();
            return single ? Math.max(0, Math.min(t, length)) : t < 0 ? rest(t, mirror ? length * 2 : length) : t;
        };
        const place = () => {
            if (chosen !== undefined && !moved()) return chosen;
            const t = position();
            if (single || daily) return t;
            const way = rest(t, mirror ? length * 2 : length);
            return way > length ? length * 2 - way : way;
        };
        const change = (f, jumps) => {
            if (daily) return;
            const kept = moved() ? undefined : chosen, before = raw();
            offset = position(); started = now(); touched = true; chosen = kept; seen += offset - before;
            f();
            // What a jump leaves out was not come past.
            if (jumps && !info.isClip) seen = raw();
            if (!info.curves) send();
        };
        const send = () => {
            if (!touched) return;
            const t = info.curves ? place() / length * frames : position();
            if (t !== sent) { sent = t; told(t); }
        };
        const events = named(info.events, frames, length), shape = {single, mirror, length, isClip: info.isClip};
        if (daily) seen = raw();
        /// The way since the picture before; the same however often it is asked for in one picture.
        const span = () => {
            if (spanned === world.frame) return span_;
            spanned = world.frame;
            let from = seen;
            const to = seen = raw();
            // Around midnight the way is the short one.
            if (daily && Math.abs(to - from) > length / 2) from += to > from ? length : -length;
            return span_ = {from, to};
        };
        const ended = [];
        let isOver = false;
        const isAtEnd = () => single && (rate < 0 ? position() <= 0 : position() >= length);
        const api = {
            play: () => { const again = isAtEnd(); change(() => { if (again) { offset = info.isClock || rate >= 0 ? 0 : length; chosen = undefined; } playing = true; isOver = false; }, again); },
            pause: () => change(() => { playing = false; }), stop: () => change(() => { playing = false; offset = 0; chosen = undefined; isOver = false; }, true),
            isPlaying: () => daily || playing && !isAtEnd(),
            getFrame: () => info.curves || info.isClock ? place() / length * frames : Math.min(frames - (single ? 0 : 1), Math.floor(place() / length * frames + 1e-9)),
            setFrame: n => change(() => {
                const at = (Number(n) || 0) / frames * length, isBack = mirror && rest(offset, length * 2) > length;
                chosen = at; offset = isBack ? length * 2 - at : at; isOver = false;
            }, true)
        };
        Object.defineProperties(api, {
            rate: {enumerable: true, get: () => rate, set: v => { const n = read('n', v, rate); if (n !== rate) change(() => { rate = n; }); }},
            frameCount: {enumerable: true, value: frames}, duration: {enumerable: true, value: length}, fps: {enumerable: true, value: frames / length}
        });
        if (info.name !== undefined) { Object.defineProperty(api, 'name', {enumerable: true, value: info.name}); api.getAnimation = () => null; }
        const own = {
            api, ended, isSingle: single, position, length, place, span, shape, isAtEnd, isTouched: () => touched,
            /// Leaves the time to the host again.
            release() { touched = false; sent = undefined; offset = info.start || 0; chosen = undefined; started = 0; rate = info.rate ?? 1; playing = !info.paused; },
            /// The names its author put on frames, each once whenever the animation comes past; also says when it is over.
            step() {
                send();
                if (info.curves) shown = evaluate();
                const {from, to} = span();
                if (!isOver && playing && isAtEnd()) { isOver = true; for (const f of ended) f(); }
                if (!events.length || to === from) return [];
                return passed(events, info.isClip && single ? Math.max(0, from) : from, to, shape);
            }
        };
        let shown, evaluate;
        if (info.curves) {
            evaluate = () => { const lead = leader?.(); return traced(info, lead ? lead.place() / lead.length : place() / length); };
            /// What it made of its property when this picture began; nothing before the first one.
            own.value = () => copy(shown);
        }
        return own;
    }
    function addPlayers(r, animations, unit) {
        for (const a of animations || []) if (!r.players.has(a.property)) r.players.set(a.property, player(Object.assign({unit: a.property === 'angles' ? unit : 1}, a), t => tell(r, 'frame:' + a.property, t), () => r.players.get(a.leader)));
    }
    /// The one of this name; without a name the one of the property a script is bound to.
    function animation(r, name) {
        if (name === undefined) return r.players.get(world.running?.of === r ? world.running.property : '')?.api ?? null;
        for (const [key, p] of r.players) if (p.api.name === name || key === name) return p.api;
        return null;
    }

    // MARK: Properties by kind of layer, with what they are when a scene says nothing.
    const base = {origin: ['v3', new Vec3(0)], angles: ['v3', new Vec3(0)], scale: ['v3', new Vec3(1)], parallaxDepth: ['v2', new Vec2(1)], solid: ['b', true],
        pathfollow: ['b', false], pathprogress: ['n', 0], pathalign: ['b', false], sortorder: ['i', 0], disablepropagation: ['b', false], visible: ['b', true]};
    const painted = Object.assign({}, base, {color: ['v3', new Vec3(1)], alpha: ['n', 1], brightness: ['n', 1], perspective: ['b', false], copybackground: ['b', true], pathdeform: ['b', false],
        pathdeformmode: ['i', 0], pathdeformorientation: ['i', 0], pathdeformprogress: ['n', 1], pathdeformwidth: ['n', 0], pathdeformlength: ['n', 0], pathdeformfeather: ['n', 0],
        pathdeformalignstart: ['b', true], pathdeformalignend: ['b', true], colorBlendMode: ['i', 0], castshadow: ['b', false], ledsource: ['b', false], nointerpolation: ['b', false], clampuvs: ['b', true], clampu: ['b', false], clampv: ['b', false]});
    const sides = ['center', 'top', 'topright', 'right', 'bottomright', 'bottom', 'bottomleft', 'left', 'topleft'], switched = ['disabled', 'enabled'];
    const tables = {
        group: base,
        image: Object.assign({}, painted, {alignment: ['s', 'center', sides], puppetshadowdepth: ['n', 0.02]}),
        shape: painted,
        text: Object.assign({}, painted, {pathdeformalign: ['b', true], text: ['s', ''], depthtest: ['s', 'enabled', switched], opaquebackground: ['b', false], backgroundcolor: ['v3', new Vec3(0)], backgroundbrightness: ['n', 1],
            pointsize: ['n', 32], font: ['s', ''], padding: ['v2', new Vec2(32)], horizontalalign: ['s', 'center', ['left', 'center', 'right']], verticalalign: ['s', 'center', ['center', 'top', 'bottom']], anchor: ['s', 'none', ['none', ...sides]],
            limitrows: ['b', false], maxrows: ['i', 1], limitwidth: ['b', false], maxwidth: ['n', 500], limituseellipsis: ['b', false], blockalign: ['b', false], spacing: ['v2', new Vec2(0)],
            msdf: ['b', false], outline: ['b', false], blur: ['b', false], dropshadow: ['b', false], outlinethickness: ['n', 4], outlinecolor: ['v3', new Vec3(0)], blursize: ['n', 6],
            dropshadowsize: ['n', 6], dropshadowopacity: ['n', 1], dropshadowcolor: ['v3', new Vec3(0)], dropshadowoffset: ['v2', new Vec2(4)]}),
        sprite: Object.assign({}, base, {size: ['n', 100], color: ['v3', new Vec3(1)], alpha: ['n', 1], brightness: ['n', 1], orientation: ['n', 0], axis: ['v3', new Vec3(0, 1, 0)], rotation: ['n', 0], occlusiontestscale: ['n', 1]}),
        model: Object.assign({}, base, {perspective: ['b', false], rootmotion: ['b', false], skin: ['n', 0], color: ['v3', new Vec3(1)], alpha: ['n', 1], brightness: ['n', 1]}),
        sound: Object.assign({}, base, {playbackmode: ['s', 'loop', ['loop', 'random', 'single']], volume: ['n', 1], mintime: ['n', 1], maxtime: ['n', 5], attenuation: ['n', 1], mindistance: ['n', 1], spatialization: ['b', false], startsilent: ['b', false], muteineditor: ['b', false]}),
        particle: base,
        camera: Object.assign({}, base, {fov: ['n', 50], zoom: ['n', 1], queuemode: ['s', 'random', ['random', 'sequential']], repeatsequence: ['b', true], disableaftercompletion: ['b', false], backgroundplay: ['b', true]}),
        light: Object.assign({}, base, {light: ['s', 'point'], color: ['v3', new Vec3(1)], intensity: ['n', 1], radius: ['n', 100], exponent: ['n', 2], innercone: ['n', 20], outercone: ['n', 30], density: ['n', 2],
            volumetricsscattering: ['n', 0.5], volumetricsexponent: ['n', 1], distance: ['n', 100], cascadedistance0: ['n', 3], cascadedistance1: ['n', 10], cascadedistance2: ['n', 100],
            lightsourcesize: ['n', 0], controlpoint: ['v3', new Vec3(2, 0, 0)], castvolumetrics: ['b', false], castshadow: ['b', false], penumbra: ['n', 1], usecookie: ['b', false]})
    };
    const instanceTypes = {alpha: ['n', 1], size: ['n', 1], count: ['n', 1], speed: ['n', 1], lifetime: ['n', 1], rate: ['n', 1], brightness: ['n', 1], colorn: ['v3', new Vec3(1)]};
    for (let i = 0; i < 8; i++) { instanceTypes['controlpoint' + i] = ['v3', new Vec3(0)]; instanceTypes['controlpointangle' + i] = ['v3', new Vec3(0)]; }
    const sceneTypes = {bloom: ['b', false], bloomstrength: ['n', 2], bloomthreshold: ['n', 0.65], clearenabled: ['b', true], clearcolor: ['v3', new Vec3(0)], ambientcolor: ['v3', new Vec3(0.3)], skylightcolor: ['v3', new Vec3(0.3)],
        fogdistance: ['b', false], fogdistancecolor: ['v3', new Vec3(0)], fogdistancestart: ['n', 1], fogdistanceend: ['n', 5], fogdistancestartdensity: ['n', 0], fogdistanceenddensity: ['n', 1],
        fogheight: ['b', false], fogheightcolor: ['v3', new Vec3(0)], fogheightstart: ['n', 1], fogheightend: ['n', -3], fogheightstartdensity: ['n', 0], fogheightenddensity: ['n', 1],
        fov: ['n', 50], nearz: ['n', 0.01], farz: ['n', 10000], camerashake: ['b', false], camerashakespeed: ['n', 3], camerashakeamplitude: ['n', 0.5], camerashakeroughness: ['n', 1],
        cameraparallax: ['b', false], cameraparallaxamount: ['n', 0.5], cameraparallaxdelay: ['n', 0.1], cameraparallaxmouseinfluence: ['n', 0.5],
        bloomhdrstrength: ['n', 2], bloomhdrthreshold: ['n', 1], bloomhdrfeather: ['n', 0.1], bloomhdrscatter: ['n', 1.619], bloomhdriterations: ['i', 8], bloomtint: ['v3', new Vec3(1)],
        perspectiveoverridefov: ['n', 95], transparentsorting: ['b', false], gravitydirection: ['v3', new Vec3(0, -1, 0)], gravitystrength: ['n', 1], windenabled: ['b', false], winddirection: ['v3', new Vec3(0.707, 0.707, 0)], windstrength: ['n', 1],
        camerafade: ['b', false], customsortorder: ['b', false], hdr: ['b', false], zoom: ['n', 1]};

    // MARK: Where a layer is
    const euler = turn => turn.extractEuler();
    /// Layers a script took away stay until the picture is done.
    const present = () => world.leaving.length ? world.layers.concat(world.leaving) : world.layers;
    const layerOf = value => present().find(l => l.api === value) ?? (typeof value === 'number' ? world.layers[value] : world.layers.find(l => l.name === value));
    const byID = id => present().find(l => l.id === id);
    const parentOf = l => l.parent === null || l.parent === undefined ? undefined : byID(l.parent);
    function local(l) { return Mat4.compose(get(l, 'origin'), get(l, 'angles'), get(l, 'scale')); }
    function parallax(l) {
        const now = world.live.parallax;
        if (!now) return null;
        const depth = l.values.parallaxDepth, origin = get(l, 'origin'), middle = world.isPerspective ? origin : new Vec3(world.canvas.x / 2, world.canvas.y / 2, 0);
        return new Vec3((origin.x - middle.x - now[0] * world.canvas.x) * depth.x * now[2], (origin.y - middle.y + now[1] * world.canvas.y) * depth.y * now[2], 0);
    }
    function placed(l, depth = 0) {
        // One that stands on a path or lies along it counts from there.
        const rail = depth < 32 ? world.live.layers?.[l.id]?.rail : undefined, path = rail && byID(rail.path);
        if (path) return (rail.place ? placed(path, depth + 1).multiply(new Mat4(rail.place)) : placed(path, depth + 1)).multiply(local(l));
        const parent = depth < 32 ? parentOf(l) : undefined;
        if (!parent) { const shift = parallax(l); return shift ? Mat4.fromTranslation(shift).multiply(local(l)) : local(l); }
        const place = placed(parent, depth + 1), held = l.attachment === null || l.attachment === undefined ? null : attachment(parent, l.attachment);
        return (held ? place.multiply(held) : place).multiply(local(l));
    }
    function isShown(l) { for (let i = 0; l && i < 32; i++, l = parentOf(l)) if (l.values.visible === false) return false; return true; }
    /// Where a joint is inside its model.
    /// `isStill` asks for its place without the swinging of the joints.
    function joint(l, index, isStill) {
        const live = world.live.layers?.[l.id], list = (isStill && live?.still) || live?.joints;
        return list && index >= 0 && list.length >= (index + 1) * 16 ? new Mat4(list.slice(index * 16, index * 16 + 16)) : new Mat4();
    }
    const indexIn = (list, key) => typeof key === 'number' ? (key >= 0 && key < (list || []).length ? key : -1) : (list || []).findIndex(item => (item.name ?? item) === key);
    function attachment(l, key) {
        const index = indexIn(l.raw.attachments, key), item = l.raw.attachments?.[index];
        return item ? joint(l, item.joint).multiply(new Mat4(item.matrix)) : null;
    }
    /// The turn that shows a layer's front, or a camera's lens, to a point; both count from the layer's own origin.
    function facing(l, center, up, isLevel) {
        const from = get(l, 'origin');
        up = up instanceof Vec3 ? up : new Vec3(0, 1, 0);
        let ahead = (center instanceof Vec3 ? center : new Vec3(0)).subtract(from);
        if (isLevel) ahead = ahead.subtract(up.multiply(ahead.dot(up)));
        if (!(ahead.lengthSqr() > 1.1920929e-7)) return null;
        const way = l.kind === 'camera' ? 1 : -1, d = new Vec3(way * ahead.x + from.x - from.x, way * ahead.y + from.y - from.y, way * ahead.z + from.z - from.z).multiply(1 / ahead.length());
        // Written out, as the signs of zeros decide how a turn by a right angle is put into numbers.
        let side = new Vec3(up.z * d.y - up.y * d.z, up.x * d.z - up.z * d.x, up.y * d.x - up.x * d.y);
        side = side.multiply(1 / side.length());
        const above = new Vec3(d.z * side.y - d.y * side.z, d.x * side.z - d.z * side.x, d.y * side.x - d.x * side.y);
        return Mat4.fromBasis(side, above, d.negate());
    }
    function look(l, center, up, isLevel, speed) {
        if (speed !== undefined) { if (typeof speed !== 'number') speed = 360; if (!Number.isFinite(speed) || speed < 0) throw new Error('Turn speed must be a finite non-negative number.'); }
        const target = facing(l, center, up, isLevel);
        if (!target) return;
        if (speed === undefined) return set(l, 'angles', euler(target));
        const step = speed * (world.frame.frameTime || 0);
        if (!(step > 0)) return;
        const now = Mat4.fromEuler(get(l, 'angles')), m = target.multiply(now.transpose()).m;
        const angle = Math.acos(Math.max(-1, Math.min(1, (m[0] + m[5] + m[10] - 1) / 2))) * degree;
        if (!(step < angle)) return set(l, 'angles', euler(target));
        let axis = new Vec3(m[6] - m[9], m[8] - m[2], m[1] - m[4]);
        if (axis.length() < 1e-6) axis = new Vec3(0, 1, 0);
        set(l, 'angles', euler(Mat4.fromRotation(step, axis).multiply(now)));
    }

    // MARK: Layers
    class Layer {
        get name() { return of(this).name; }
        set name(value) { if (value !== null && value !== undefined) of(this).name = String(value); }
        getAnimation(name) { return animation(of(this), name); }
        getTransformMatrix() { return drawn(of(this)); }
        rotateObjectSpace(angles) { const l = of(this); set(l, 'angles', euler(Mat4.fromEuler(get(l, 'angles')).multiply(Mat4.fromEuler(new Vec3(angles).multiply(degree))))); }
        lookAt(center, up) { look(of(this), center, up, false); }
        lookAtSmooth(center, turnSpeed = 360, up) { look(of(this), center, up, false, turnSpeed); }
        lookAtYaw(center, up) { look(of(this), center, up, true); }
        lookAtYawSmooth(center, turnSpeed = 360, up) { look(of(this), center, up, true, turnSpeed); }
        setParent(parent, second, third) {
            const l = of(this), next = parent === null || parent === undefined ? null : layerOf(parent);
            if (next === undefined) throw new Error('Invalid parent configuration.');
            for (let p = next, i = 0; p && i < 64; i++, p = parentOf(p)) if (p === l) throw new Error('Invalid parent configuration.');
            const isHeld = typeof second === 'string' || typeof second === 'number', keeps = isHeld ? third : second, before = keeps ? placed(l) : null;
            l.parent = next ? next.id : null; l.attachment = next && isHeld ? second : null;
            if (typeof l.attachment === 'number') l.attachment = next.raw.attachments?.[l.attachment]?.name ?? null;
            tell(l, 'parent', l.parent ?? 'none'); tell(l, 'attachment', l.attachment ?? 'none');
            if (!before) return;
            const held = l.attachment === null || !next ? null : attachment(next, l.attachment), place = next ? (held ? placed(next).multiply(held) : placed(next)) : new Mat4();
            const parts = place.inverse().multiply(before).decompose(), shift = next ? null : parallax(l);
            set(l, 'origin', shift ? parts.translation.subtract(shift) : parts.translation); set(l, 'angles', parts.rotation); set(l, 'scale', parts.scale);
        }
        getParent() { return parentOf(of(this))?.api ?? null; }
        getChildren() { const id = of(this).id; return present().filter(l => l.parent === id).map(l => l.api); }
        getAttachmentIndex(name) { return indexIn(of(this).raw.attachments, String(name)); }
        getAttachmentMatrix(key) { const l = of(this), held = attachment(l, key); return held ? placed(l).multiply(held) : drawn(l); }
        getAttachmentOrigin(key) { return this.getAttachmentMatrix(key).translation(); }
        getAttachmentAngles(key) { return this.getAttachmentMatrix(key).extractEuler(); }
    }
    accessors(Layer.prototype, base);

    class EffectLayer extends Layer {
        get size() { return sizeOf(of(this)); }
        getEffect(name) { const list = of(this).effects; return (typeof name === 'number' ? list[name] : list.find(e => e.name === name))?.api ?? null; }
        getEffectCount() { return of(this).effects.length; }
        transformAttachmentToTexture(layer, name) {
            const l = of(this), other = layerOf(layer), held = other && attachment(other, name);
            const size = sizeOf(l), center = middle(l, size), place = placed(l).inverse().multiply(held ? placed(other).multiply(held) : other ? placed(other) : new Mat4()), m = place.m;
            const x = m[0] / size.x, y = -m[1] / size.y, long = Math.hypot(x, y), c = x / long, s = y / long;
            return new Mat3([c, s, 0, s, -c, 0, (m[12] - center.x - 0.5) / size.x + 0.5, 0.5 - (m[13] - center.y - 0.5) / size.y, 1]);
        }
    }
    accessors(EffectLayer.prototype, painted);
    function sizeOf(l) {
        const measured = l.kind === 'text' ? host.measure(l.id, l.values) : null;
        return new Vec2(...(measured?.slice(0, 2) || l.size || [1, 1]));
    }
    /// Where a layer's picture is; that of a text lies beside its origin.
    function drawn(l) {
        const aside = l.kind === 'text' ? host.measure(l.id, l.values) : null;
        return aside?.length === 4 ? placed(l).multiply(Mat4.fromTranslation(new Vec3(aside[2], aside[3], 0))) : placed(l);
    }
    /// The middle of a layer beside its origin.
    function middle(l, size) {
        if (l.kind === 'text') {
            const measured = host.measure(l.id, l.values);
            if (measured?.length === 4) return new Vec2(measured[2], measured[3]);
            const a = l.values.horizontalalign, b = l.values.verticalalign; return new Vec2(a === 'left' ? size.x / 2 : a === 'right' ? -size.x / 2 : 0, b === 'top' ? -size.y / 2 : b === 'bottom' ? size.y / 2 : 0); }
        const side = l.values.alignment || 'center';
        return new Vec2(side.includes('left') ? size.x / 2 : side.includes('right') ? -size.x / 2 : 0, side.includes('top') ? -size.y / 2 : side.includes('bottom') ? size.y / 2 : 0);
    }

    class ShapeLayer extends EffectLayer {}
    class TextLayer extends EffectLayer {}
    accessors(TextLayer.prototype, tables.text);

    // Layers whose joints are moved by animations.
    const animated = {
        getAnimationLayerCount() { return of(this).tracks.length; },
        getAnimationLayer(name) { const list = of(this).tracks; return (typeof name === 'number' ? list[name] : list.find(t => t.values.name === name))?.api ?? null; },
        createAnimationLayer(animation, config) { return addTrack(of(this), animation, config, false); },
        playSingleAnimation(animation, config) { return addTrack(of(this), animation, config, true); },
        destroyAnimationLayer(which) {
            const l = of(this), index = typeof which === 'number' ? which : l.tracks.findIndex(t => t.api === which || t.values.name === which);
            if (!l.tracks[index]) return false;
            removeTrack(l, l.tracks[index]);
            return true;
        }
    };
    function mixIn(type, methods) { for (const key in methods) Object.defineProperty(type.prototype, key, {value: methods[key], writable: true, configurable: true}); }
    class ImageLayer extends EffectLayer {
        getTextureAnimation() { return of(this).sheet?.api ?? null; }
        getVideoTexture() { return of(this).video ?? null; }
        getBoneCount() { return of(this).raw.bones?.length ?? 0; }
        getBoneIndex(name) { return indexIn(of(this).raw.bones, String(name)); }
        getBoneParentIndex(child) { const l = of(this); return l.raw.bones?.[indexIn(l.raw.bones, child)]?.parent ?? -1; }
        getBoneTransform(bone) { const l = of(this); if (!l.raw.bones?.length) return new Mat4(); return placed(l).multiply(bent(l, indexIn(l.raw.bones, bone))); }
        setBoneTransform(bone, transform) { const l = of(this), index = indexIn(l.raw.bones, bone); if (index >= 0) bend(l, index, inner(l, index, placed(l).inverse().multiply(transform))); }
        getLocalBoneTransform(bone) { const l = of(this), index = indexIn(l.raw.bones, bone); return index < 0 ? new Mat4() : l.bends?.get(index)?.copy() ?? inner(l, index, joint(l, index, true), true); }
        setLocalBoneTransform(bone, transform) { const l = of(this), index = indexIn(l.raw.bones, bone); if (index >= 0) bend(l, index, new Mat4(transform)); }
        getLocalBoneAngles(bone) { return this.getLocalBoneTransform(bone).decompose().rotation.divide(degree); }
        setLocalBoneAngles(bone, angles) { const p = this.getLocalBoneTransform(bone).decompose(); this.setLocalBoneTransform(bone, Mat4.compose(p.translation, new Vec3(angles).multiply(degree), p.scale)); }
        getLocalBoneOrigin(bone) { return this.getLocalBoneTransform(bone).translation(); }
        setLocalBoneOrigin(bone, origin) { this.setLocalBoneTransform(bone, this.getLocalBoneTransform(bone).translation(new Vec3(origin))); }
        applyBonePhysicsImpulse(bone, move, turn) { const a = new Vec3(move), b = new Vec3(turn); command(of(this), 'push', {bone: bone ?? '', move: [a.x, a.y, a.z], turn: [b.x, b.y, b.z]}); }
        resetBonePhysicsSimulation(bone) { command(of(this), 'rest', {bone: bone ?? ''}); }
        getBlendShapeIndex(name) { return (of(this).raw.shapes || []).indexOf(String(name)); }
        getBlendShapeWeight(which) { const l = of(this), index = shapeOf(l, which); return index < 0 ? 0 : l.shapes?.get(index) ?? world.live.layers?.[l.id]?.shapes?.[index] ?? 0; }
        setBlendShapeWeight(which, weight) { const l = of(this), index = shapeOf(l, which); if (index >= 0) (l.shapes ??= new Map()).set(index, read('n', weight, 0)); }
    }
    accessors(ImageLayer.prototype, tables.image);
    mixIn(ImageLayer, animated);
    const shapeOf = (l, which) => { const list = l.raw.shapes || [], index = typeof which === 'number' ? which : list.indexOf(String(which)); return index >= 0 && index < list.length ? index : -1; };
    const parentJoint = (l, index) => l.raw.bones?.[index]?.parent ?? -1;
    /// A joint where scripts have put it in this picture, or where its animation holds it.
    function bent(l, index) {
        if (index < 0) return new Mat4();
        if (!l.bends?.size) return joint(l, index);
        const parent = parentJoint(l, index), own = l.bends.get(index) ?? inner(l, index, joint(l, index, true), true);
        return parent < 0 ? own : bent(l, parent).multiply(own);
    }
    function inner(l, index, matrix, isPlain) { const parent = parentJoint(l, index); return parent < 0 ? matrix : (isPlain ? joint(l, parent, true) : bent(l, parent)).inverse().multiply(matrix); }
    function bend(l, index, matrix) { (l.bends ??= new Map()).set(index, matrix); }

    class ModelLayer extends Layer {
        get rootMotionDeltaTranslation() { return new Vec3(...(world.live.layers?.[of(this).id]?.walk || [0, 0, 0]).slice(0, 3)); }
        get rootMotionDeltaYaw() { return world.live.layers?.[of(this).id]?.walk?.[3] ?? 0; }
    }
    accessors(ModelLayer.prototype, tables.model);
    mixIn(ModelLayer, animated);
    class SpriteLayer extends Layer {}
    accessors(SpriteLayer.prototype, tables.sprite);

    const command = (l, action, more) => { if (world.commands.length < 256) world.commands.push(Object.assign({id: l.id, action}, more)); };
    class Played extends Layer {
        play() { const l = of(this); l.isPlaying = l.canPlay; command(l, 'play'); }
        pause() { const l = of(this); l.isPlaying = false; command(l, 'pause'); }
        stop() { const l = of(this); l.isPlaying = false; command(l, 'stop'); }
        isPlaying() { return of(this).isPlaying; }
    }
    class SoundLayer extends Played {}
    delete tables.sound.visible;
    accessors(SoundLayer.prototype, tables.sound);
    Object.defineProperty(SoundLayer.prototype, 'visible', {value: undefined, writable: true, configurable: true});
    class ParticleLayer extends Played {
        emitParticles(count = 1) { const n = Math.floor(read('n', count, 0)); if (n > 0) command(of(this), 'emit', {count: Math.min(n, 100000)}); }
        get instance() { return of(this).instance.api; }
    }
    class Instance { getAnimation(name) { return animation(of(this), name); } }
    accessors(Instance.prototype, instanceTypes);
    class LightLayer extends Layer {}
    accessors(LightLayer.prototype, tables.light);

    // MARK: Cameras
    class CameraLayer extends Layer {
        getPathCount() { return of(this).paths.length; }
        getPath(which) { return pathOf(of(this), which)?.api ?? null; }
        getCurrentPath() { return of(this).path?.api ?? null; }
        playPath(which) { const l = of(this); return ask(l, pathOf(l, which), false); }
        queuePath(which) { const l = of(this), path = pathOf(l, which); if (!path?.values.visible || l.isFinished) return false; l.queued = path; return true; }
        skipPath() { const l = of(this); if (!l.isFinished) { l.wanted = null; l.skips = true; } }
        restartSequence() {
            const l = of(this);
            for (const path of l.paths) { path.wasFlown = false; path.run?.rewind(); }
            Object.assign(l, {wanted: null, queued: null, skips: false, isFinished: false, hasFlown: false, startsOver: true, deck: []});
        }
        isSequenceFinished() { return of(this).isFinished; }
    }
    accessors(CameraLayer.prototype, tables.camera);
    function pathOf(l, which) {
        if (typeof which === 'number') return l.paths[which];
        if (typeof which === 'string') return l.paths.find(p => p.values.name === which);
        return which && typeof which === 'object' ? l.paths.find(p => p.api === which) ?? l.paths.find(p => p.id === String(which.id)) : undefined;
    }
    /// The clock of one path. It only goes on in pictures in which its camera flies.
    function pathClock(raw) {
        const frames = Math.max(1, raw.frames || 1), length = secondsOf(raw), single = raw.mode === 'single', mirror = raw.mode === 'mirror', daily = raw.mode === 'timeofday', by = mirror ? length * 2 : length;
        const today = () => (world.frame.timeOfDay || 0) * length;
        let at = daily ? today() : raw.start || 0, isPaused = !!raw.paused, isFinished = false, rate = raw.rate ?? 1;
        const place = () => daily ? today() : at > length ? by - at : at;
        return {
            frames, length, daily, shape: {single, mirror, length}, place, isFinished: () => isFinished, isPlaying: () => daily || !isPaused && !isFinished, getFrame: () => place() / length * frames,
            get rate() { return rate; }, set rate(v) { rate = read('n', v, rate); },
            step(delta) {
                let from = at;
                if (daily) { at = today(); if (Math.abs(at - from) > length / 2) from += at > from ? length : -length; return {from, to: at}; }
                if (isPaused || isFinished) return {from, to: from};
                let to = at + delta * rate;
                if (single) { if (rate < 0 ? to <= 0 : to >= length) { to = rate < 0 ? 0 : length; isFinished = true; } at = to; } else { at = to % by; if (at < 0) at += by; }
                return {from, to};
            },
            /// Goes on from where it is, or from the start if it was through.
            play() { if (isFinished) { at = 0; isFinished = false; } isPaused = false; },
            pause() { isPaused = true; }, stop() { if (!daily) { at = 0; isPaused = true; isFinished = false; } },
            reset() { if (!daily) { at = 0; if (isFinished) { isFinished = false; isPaused = true; } } },
            setFrame(n) { if (daily || !Number.isFinite(Number(n))) return; at = Math.max(0, Math.min(frames, Number(n))) / frames * length; if (isFinished) { isFinished = false; isPaused = true; } },
            rewind() { at = 0; isFinished = false; isPaused = !!raw.paused; }
        };
    }
    function preparePaths(l) {
        Object.assign(l, {path: null, wanted: null, queued: null, skips: false, startsOver: false, isFinished: false, hasFlown: false, deck: [], dealt: undefined, repeated: undefined});
        l.paths = (l.raw.paths || []).map((raw, index) => {
            const types = {name: ['s', ''], visible: ['b', true]}, r = record(String(raw.id ?? index), types, raw, {index});
            const shared = r.shared = raw.clock ? player(raw, () => {}) : null, run = shared ? null : pathClock(raw);
            r.run = run; r.frames = Math.max(1, raw.frames || 1); r.length = secondsOf(raw); r.events = named(raw.events, r.frames, r.length);
            r.isThrough = () => shared ? shared.isAtEnd() : run.isFinished();
            r.place = () => (shared || run).place();
            const clock = shared ? shared.api : run;
            const api = r.api = {play() { ask(l, r, false); }, pause: () => clock.pause(), stop: () => clock.stop(), restart() { clock.stop(); ask(l, r, true); },
                reset() { if (run) return run.reset(); const goes = clock.isPlaying(); clock.stop(); if (goes) clock.play(); },
                isPlaying: () => clock.isPlaying(), getFrame: () => clock.getFrame(), setFrame: n => clock.setFrame(n), getAnimation: () => null};
            Object.defineProperties(api, {id: {enumerable: true, value: r.id}, clockSource: {enumerable: true, value: raw.mode === 'timeofday' ? 'timeofday' : shared ? 'global' : 'local'}, fps: {enumerable: true, value: raw.fps},
                frameCount: {enumerable: true, value: r.frames}, duration: {enumerable: true, value: r.length}, rate: {enumerable: true, get: () => clock.rate, set: v => { clock.rate = v; }}});
            records.set(api, r); accessors(api, types);
            return r;
        });
    }
    /// Makes a path the next one; the one that is on its way already just goes on.
    function ask(l, path, isAgain) {
        if (!path?.values.visible) return false;
        const isNew = isAgain || path.isThrough() || l.isFinished || l.path !== path || l.wanted === path;
        if (path.shared) path.shared.api.play(); else { if (isAgain) path.run.rewind(); path.run.play(); }
        l.isFinished = false; l.skips = false;
        l.wanted = isNew || l.startsOver ? path : null;
        return true;
    }
    const report = (l, type, path) => world.later.push({layer: l, name: 'cameraEvent', event: path ? {type, path: path.values.name, pathid: path.id} : {type}});
    /// The next path by itself: in their order, or any that this round has not shown and that is not the one before.
    function deal(l, before) {
        const isGood = p => p.values.visible && (l.values.repeatsequence || !p.wasFlown) && !(p.shared && p.isThrough());
        let same;
        for (let i = 0, index = before?.index ?? -1; i < l.paths.length * 2; i++) {
            if (l.values.queuemode === 'sequential') index = (index + 1) % l.paths.length;
            else {
                if (!l.deck.length) l.deck = l.paths.filter(p => p.values.visible).map(p => p.index);
                if (!l.deck.length) return null;
                let place = Math.floor(Math.random() * l.deck.length);
                if (l.deck[place] === l.dealt && l.deck.length > 1) place = (place + 1) % l.deck.length;
                index = l.dealt = l.deck.splice(place, 1)[0];
            }
            const path = l.paths[index];
            if (!isGood(path)) continue;
            if (!l.skips || path !== before) return path;
            same = path;
        }
        return same ?? null;
    }
    function fly(l, delta) {
        if (l.repeated !== l.values.repeatsequence) {
            if (l.repeated !== undefined) { l.isFinished = l.hasFlown = false; for (const p of l.paths) { p.wasFlown = false; if (p !== l.path && p.isThrough()) p.run?.rewind(); } if (l.path && !l.values.repeatsequence) l.path.wasFlown = l.hasFlown = true; }
            l.repeated = l.values.repeatsequence;
        }
        for (const p of l.paths) if (!p.values.visible) {
            if (l.wanted === p) l.wanted = null;
            if (l.queued === p) l.queued = null;
            if (l.path === p && !l.isFinished) l.path = null;
            l.deck = l.deck.filter(index => index !== p.index);
        } else if (p.wasHidden && l.values.queuemode !== 'sequential' && !l.deck.includes(p.index)) l.deck.push(p.index);
        for (const p of l.paths) p.wasHidden = !p.values.visible;
        if (l.isFinished || !l.paths.some(p => p.values.visible)) return;
        const before = l.startsOver ? null : l.path;
        let now = before, starts = false;
        l.startsOver = false;
        if (now?.isThrough() && !l.wanted) { if (l.values.repeatsequence) now.run?.rewind(); now = null; }
        if (!now || l.skips || l.wanted) {
            const isSkipping = l.skips && !!now;
            let next = l.wanted;
            if (!next && l.queued) { const path = l.queued; l.queued = null; if (ask(l, path, false)) next = path; }
            const isAsked = !!next;
            l.wanted = null;
            next ??= deal(l, before);
            l.skips = false;
            if (!next) {
                if (!l.values.repeatsequence && l.hasFlown) {
                    l.isFinished = true;
                    report(l, 'allpathscompleted');
                    if (l.values.disableaftercompletion) { set(l, 'visible', false); if (world.chosenCamera === l.id) world.forgetCamera(); }
                } else l.path = null;
                return;
            }
            starts = isAsked || !isSkipping || next !== before;
            next.wasFlown = l.hasFlown = true;
            now = l.path = next;
        }
        const wasThrough = now.isThrough(), {from, to} = now.shared ? now.shared.span() : now.run.step(delta);
        if (starts) report(l, 'pathstarted', now);
        if (from !== to) for (const event of passed(now.events, from, to, now.shared ? now.shared.shape : now.run.shape)) world.later.push({layer: l, name: 'animationEvent', event});
        if (now.isThrough() && (from !== to || !wasThrough)) report(l, 'pathcompleted', now);
    }
    function activeCamera() {
        const chosen = world.chosenCamera === null ? undefined : byID(world.chosenCamera);
        if (chosen && isShown(chosen)) return chosen;
        // A chosen camera that went away is not chosen again by itself.
        if (world.chosenCamera !== null) world.forgetCamera();
        return world.layers.findLast(l => l.kind === 'camera' && isShown(l));
    }
    function stepCameras() {
        const now = activeCamera(), delta = world.lastFlight === undefined ? 0 : Math.max(0, world.frame.time - world.lastFlight);
        world.lastFlight = world.frame.time;
        for (const l of world.layers) {
            if (l.kind !== 'camera' || !l.paths.length) continue;
            // Where its path has carried it.
            const flown = world.live.layers?.[l.id]?.flown;
            if (flown) for (const [key, at] of [['origin', 0], ['angles', 3]]) if (!l.dirty.has(key)) l.values[key] = new Vec3(...flown.slice(at, at + 3));
            if (isShown(l) && (l === now || l.values.backgroundplay)) fly(l, delta);
            tell(l, 'path', l.path ? [l.path.index, l.path.place()] : [-1, 0]);
        }
        if (now !== world.lastCamera) {
            for (const [l, type] of [[world.lastCamera, 'cameradeactivated'], [now, 'cameraactivated']]) if (l) report(l, type);
            world.lastCamera = now;
        }
    }

    // MARK: Effects and materials
    class Effect {
        get name() { return of(this).name; }
        set name(value) { of(this).name = String(value); }
        getAnimation(name) { return animation(of(this), name); }
        getMaterialCount() { return of(this).materials.length; }
        getMaterial(which = 0) { return of(this).materials[which]?.api ?? null; }
        setMaterialProperty(name, value) { for (const m of of(this).materials) if (m.types[name]) set(m, name, value); }
        executeMaterialFunction(name) { const e = of(this); command(e.layer, 'effect', {effect: e.id, function: String(name)}); }
    }
    const effectTypes = {visible: ['b', true]};
    accessors(Effect.prototype, effectTypes);
    const drawing = {blending: ['s', 'normal', ['normal', 'translucent', 'additive', 'alphatocoverage', 'screen', 'multiply', 'subtractive', 'exclusion', 'lighten', 'darken', 'modulate2x', 'negativetint', 'inversemultiply', 'modulatedadditive']],
        colorwrite: ['s', 'enabled', ['enabled', 'disabled']], depthtest: ['s', 'disabled', ['enabled', 'disabled']], depthwrite: ['s', 'disabled', ['enabled', 'disabled']], cullmode: ['s', 'nocull', ['normal', 'nocull']],
        alphawriting: ['s', 'default', ['default', 'enabled', 'disabled']], castshadow: ['b', true], castshadowalphatocoverage: ['b', false]};
    function material(raw, layer) {
        const types = Object.assign({}, drawing), values = Object.assign({}, raw.states, raw.values);
        for (const key in raw.values) types[key] = [typeOf(raw.values[key]), 0];
        const m = record(raw.id, types, values, {name: raw.name, file: raw.file, layer});
        m.api = {getAnimation: name => animation(m, name)};
        records.set(m.api, m); accessors(m.api, types);
        addPlayers(m, raw.animations);
        return m;
    }
    function effect(raw, layer) {
        const e = record(raw.id, effectTypes, raw, {name: raw.name || '', layer});
        e.api = new Effect(); records.set(e.api, e);
        e.materials = (raw.materials || []).map(m => material(m, layer));
        return e;
    }

    // MARK: Animation layers
    const trackTypes = {name: ['s', ''], rate: ['n', 1], blend: ['n', 1], visible: ['b', true], additive: ['b', false], blendin: ['b', true], blendout: ['b', true], blendtime: ['n', 0.5]};
    class Track {
        getAnimation(name) { return animation(of(this), name); }
        get fps() { return of(this).player.api.fps; }
        get frameCount() { return of(this).player.api.frameCount; }
        get duration() { return of(this).player.length; }
        play() { of(this).player.api.play(); }
        pause() { of(this).player.api.pause(); }
        stop() { of(this).player.api.stop(); }
        isPlaying() { return of(this).player.api.isPlaying(); }
        getFrame() { return of(this).player.api.getFrame(); }
        setFrame(frame) { of(this).player.api.setFrame(frame); }
        addEndedCallback(callback) { if (typeof callback === 'function') { const s = world.running; of(this).player.ended.push(() => world.call(s, callback)); } }
        setBlendParameter() { return false; }
        getBlendParameter(name) { throw new Error('No blend parameter: ' + String(name)); }
        resetBlendParameter() { return false; }
        resetBlendParameters() { return false; }
        requestTarget() { return false; }
        getTarget() { return ''; }
        getState() { return ''; }
        getAvailableTargetRequests() { return []; }
    }
    accessors(Track.prototype, trackTypes);
    Object.defineProperty(Track.prototype, 'rate', {enumerable: true, get() { return get(of(this), 'rate'); }, set(value) { const t = of(this); set(t, 'rate', value); t.player.api.rate = t.values.rate; }});
    function track(raw, l, more) {
        const clip = (l.raw.clips || []).find(c => c.id === raw.animation) || {frames: raw.frames, fps: raw.fps, mode: raw.mode, events: []};
        const t = record(raw.id, trackTypes, raw, Object.assign({layer: l, animation: raw.animation}, more));
        t.player = player({isClip: true, events: clip.events, frames: clip.frames, fps: clip.fps, mode: more?.isSingle ? 'single' : clip.mode, rate: t.values.rate, since: more?.isNew ? undefined : 0}, time => tell(t, 'time', time));
        t.api = new Track(); records.set(t.api, t);
        return t;
    }
    let made = 0;
    function addTrack(l, animation, config, isSingle) {
        const given = Object.assign({}, typeof animation === 'object' && animation ? animation : {animation}, config), clips = l.raw.clips || [];
        const wanted = given.animation ?? given.name, clip = clips.find(c => c.name === wanted) ?? clips.find(c => c.id === wanted);
        if (!clip || l.tracks.length >= 64) return null;
        const t = track(Object.assign({}, given, {name: given.name ?? clip.name, animation: clip.id, id: l.id + '/animation/new' + (++made)}), l, {isNew: true, isSingle});
        l.tracks.push(t);
        t.player.api.setFrame(0);
        listTracks(l);
        return t.api;
    }
    function removeTrack(l, t) { l.tracks = l.tracks.filter(other => other !== t); t.isAlive = false; if (t.isNew) listTracks(l); else tell(t, 'removed', true), l.removed = (l.removed || []).concat(t); }
    function listTracks(l) { tell(l, 'tracks', l.tracks.filter(t => t.isNew).map(t => ({id: t.id, animation: t.animation, single: !!t.isSingle, blend: t.values.blend, additive: t.values.additive, blendin: t.values.blendin, blendout: t.values.blendout, blendtime: t.values.blendtime}))); }
    /// Animations a script added come and go softly.
    function stepTracks(l) {
        for (const t of l.tracks) {
            for (const event of t.player.step()) world.later.push({layer: l, name: 'animationEvent', event});
            if (!t.isNew) continue;
            if (t.isSingle && t.player.position() >= t.player.length) removeTrack(l, t);
        }
    }

    // MARK: Films
    function film(l) {
        let rate = 1, loop = true, isOn = true, over = 0;
        const now = () => world.live.layers?.[l.id]?.video ?? [0, l.raw.video?.duration ?? 0, 0], send = more => tell(l, 'video', Object.assign({rate, loop, playing: isOn}, more)), ended = [];
        let seeks = 0;
        const seek = time => send({seek: time, seeks: ++seeks});
        l.stepFilm = () => { const count = now()[2]; if (count > over) { over = count; if (!loop) isOn = false; for (const f of ended) f(); } };
        return {get duration() { return now()[1]; }, get rate() { return rate; }, set rate(v) { rate = read('n', v, rate); send(); }, get loop() { return loop; }, set loop(v) { loop = !!v; send(); },
            play() { isOn = true; send(); }, pause() { isOn = false; send(); }, stop() { isOn = false; seek(0); }, isPlaying: () => isOn, getCurrentTime: () => now()[0],
            setCurrentTime(t) { seek(Math.max(0, read('n', t, 0))); }, addEndedCallback(f) { if (typeof f === 'function') { const s = world.running; ended.push(() => world.call(s, f)); } }};
    }

    // MARK: Making layers
    /// What is left of a layer that is gone: everything answers with nothing.
    const remains = new Map();
    function bury(l) {
        const type = Object.getPrototypeOf(l.api);
        if (!remains.has(type)) {
            const empty = {};
            for (let p = type; p && p !== Object.prototype; p = Object.getPrototypeOf(p)) for (const [key, own] of Object.entries(Object.getOwnPropertyDescriptors(p)))
                if (key !== 'constructor' && !Object.hasOwn(empty, key)) Object.defineProperty(empty, key, typeof own.value === 'function' ? {enumerable: true, value: () => undefined} : {enumerable: true, get() { return undefined; }, set() {}});
            remains.set(type, empty);
        }
        l.isAlive = false;
        Object.setPrototypeOf(l.api, remains.get(type));
    }
    // Scripts that go through everything an object has also come past what it can do.
    for (const type of [Layer, EffectLayer, ImageLayer, ModelLayer, Played, ParticleLayer, Instance, CameraLayer, Effect]) for (const [key, own] of Object.entries(Object.getOwnPropertyDescriptors(type.prototype)))
        if (key !== 'constructor') Object.defineProperty(type.prototype, key, Object.assign(own, {enumerable: true}));
    const classes = {group: Layer, image: ImageLayer, shape: ShapeLayer, text: TextLayer, sprite: SpriteLayer, model: ModelLayer, sound: SoundLayer, particle: ParticleLayer, camera: CameraLayer, light: LightLayer};
    /// Fills in what only the host knows of a layer, once it has loaded its files.
    function describe(l, raw) {
        l.raw = raw; l.size = raw.size || l.size; l.config = raw.config ?? l.config; l.source = raw.source ?? l.source;
        addPlayers(l, raw.animations, degree);
        if (raw.sheet && !l.sheet) l.sheet = player(Object.assign({since: 0}, raw.sheet), t => tell(l, 'time:sheet', t));
        if (l.sheet) l.sheet.api.join = () => { l.sheet.release(); l.dirty.delete('time:sheet'); (l.dropped ??= []).push('time:sheet'); };
        if (raw.video) l.video ??= film(l);
        const isKnown = l.isCopy && l.effects?.length === (raw.effects || []).length;
        if (!isKnown) l.effects = (raw.effects || []).map(e => effect(e, l));
        if (!isKnown || l.materials.length !== (raw.materials || []).length) l.materials = (raw.materials || []).map(m => material(m, l));
        if (!isKnown || l.tracks.length !== (raw.tracks || []).length) l.tracks = (raw.tracks || []).map(t => track(t, l)).concat((l.tracks || []).filter(t => t.isNew));
        if (l.kind === 'camera') preparePaths(l);
        if (l.kind === 'text' && (raw.textMetrics?.live || l.id < 0)) host.prepare(l.id);
    }
    function makeLayer(raw) {
        const values = raw.values || {}, kind = classes[raw.kind] ? raw.kind : typeof values.text === 'string' ? 'text' : raw.kind ? 'group' : 'image';
        const knots = Object.fromEntries(Object.keys(raw.knots || {}).map(key => [key, ['v3', new Vec3(0)]]));
        const l = record(raw.id, raw.knots ? Object.assign({}, tables[kind], knots) : tables[kind], raw.knots ? Object.assign({}, values, raw.knots) : values, {kind, name: raw.name ?? '', parent: raw.parent ?? null, attachment: raw.attachment ?? null, canPlay: !raw.isMissing && !(kind === 'sound' && !(Array.isArray(values.sound) ? values.sound.length : values.sound ?? true)), isPlaying: false, size: raw.size, tracks: []});
        l.isPlaying = l.canPlay && !values.startsilent;
        l.api = new classes[kind](); records.set(l.api, l);
        if (kind === 'particle') {
            const own = raw.instance || {};
            l.instance = record(l.id, instanceTypes, own.values, {layer: l});
            l.instance.api = new Instance(); records.set(l.instance.api, l.instance);
            addPlayers(l.instance, own.animations);
        }
        describe(l, raw);
        return l;
    }
    /// A single value of a layer, as the older renderers describe them.
    function loose(raw, layer) {
        const types = {};
        for (const key in raw.values) types[key] = [typeOf(raw.values[key]), 0];
        const r = record(raw.id, types, raw.values, {layer, isLoose: true}), a = raw.animation, options = a?.options || {};
        r.api = {getAnimation: () => r.players.get('value')?.api ?? null};
        records.set(r.api, r); accessors(r.api, types);
        if (raw.alias) Object.defineProperty(r.api, raw.alias, {get: () => get(r, 'value'), set: v => set(r, 'value', v)});
        if (a) {
            const handle = h => h && h.enabled !== false ? [h.x || 0, h.y || 0] : null, keys = (a.c0 || []).slice(0, 4096).map(k => [k.frame, k.value, handle(k.front), handle(k.back), k.step]).sort((x, y) => x[0] - y[0]);
            const p = player({frames: options.length || keys[keys.length - 1]?.[0], fps: options.fps, mode: options.mode || 'loop', paused: options.startpaused, curves: [keys], rate: options.rate, since: undefined}, () => {});
            r.players.set('value', p);
            let shown;
            // Those renderers do not know the curve, so they are told the value itself.
            r.follow = () => { p.step(); const v = p.value(); if (v !== shown && (shown !== undefined || p.api.isPlaying())) tell(r, 'value', v); shown = v; };
        }
        return r;
    }
    function makeScene(values, animations) {
        const r = record('scene', sceneTypes, values, {name: ''});
        addPlayers(r, animations);
        return r;
    }

    /// Everything that changed since the last answer.
    function collect() {
        const layers = [], objects = [], note = (r, list) => { const change = changes(r); if (change) list.push(change); };
        for (const l of world.layers) {
            if (l.shapes?.size || l.wasShaped) {
                tell(l, 'shapes', l.shapes?.size ? [...l.shapes] : null);
                l.wasShaped = !!l.shapes?.size; l.shapes = undefined;
            }
            if (l.bends?.size || l.wasBent) {
                tell(l, 'bones', l.bends?.size ? [...l.bends].map(([index, m]) => [index, ...m.m]) : null);
                l.wasBent = !!l.bends?.size; l.bends = undefined;
            }
            const own = changes(l), inside = l.instance && changes(l.instance);
            if (inside) { const values = own?.values ?? {}; for (const key in inside.values) values['instance:' + key] = inside.values[key]; layers.push({id: l.id, values}); }
            else if (own) layers.push(own);
            for (const e of l.effects) {
                note(e, objects);
                for (const m of e.materials) notes(m, objects);
            }
            for (const m of l.materials) notes(m, objects);
            for (const t of l.tracks) note(t, objects);
            for (const t of l.removed || []) note(t, objects);
            l.removed = undefined;
        }
        return {layers, objects};
    }
    /// A material's own values are told one by one, as the host keeps them.
    function notes(m, objects) {
        const change = changes(m);
        if (!change) return;
        const own = {};
        for (const key in change.values) {
            const isTime = key.startsWith('frame:'), name = isTime ? key.slice(6) : key;
            if (drawing[name]) own[name] = change.values[key];
            else objects.push({id: m.id + '/' + name, values: {[isTime ? 'frame:value' : 'value']: change.values[key]}});
        }
        if (Object.keys(own).length) objects.push({id: m.id, values: own});
    }
    function everyRecord(f) {
        for (const l of world.layers) { f(l); if (l.instance) f(l.instance); for (const e of l.effects) { f(e); e.materials.forEach(f); } l.materials.forEach(f); l.tracks.forEach(f); }
    }
    return {loose, bury, tell, of, adopt: (api, r) => { records.set(api, r); }, get, set, isVector, read, plain, player, animation, makeLayer, makeScene, describe, collect, changes, refresh, everyRecord, layerOf, byID, placed, isShown, sizeOf, middle, activeCamera, stepCameras, forgetClocks: () => clocks.clear(), stepTracks, sceneTypes, tables, accessors};
})
