// Runs the scripts of one scene. Written from the public SceneScript interface, not engine source.
// Lives only inside the disposable script worker; no native objects are exposed to JS.
(function (math, makeObjects, native) {
    'use strict';
    const {Vec2, Vec3, Vec4, Mat3, Mat4, WEMath, WEVector, WEColor} = math;
    const modules = Object.freeze({WEMath: Object.freeze(WEMath), WEVector: Object.freeze(WEVector), WEColor: Object.freeze(WEColor)});
    const world = {frame: {}, live: {}, layers: [], leaving: [], commands: [], later: [], loose: [], canvas: new Vec2(1920, 1080), isPerspective: false, chosenCamera: null, lastCamera: undefined, lastFlight: undefined,
        forgetCamera() { world.chosenCamera = null; scene.values.activecamera = null; scene.dirty.add('activecamera'); },
        running: null, call: (script, f, ...more) => within(script, () => f(...more))};
    const host = {
        measure: (id, values) => native.measure(id, JSON.stringify(values, configured)),
        prepare: id => native.prepare(id)
    };
    const objects = makeObjects(math, world, host);
    const {of, isVector, plain, layerOf, byID} = objects;
    const hookNames = ['init', 'update', 'destroy', 'resizeScreen', 'applyUserProperties', 'applyGeneralSettings', 'animationEvent', 'cameraEvent', 'cursorEnter', 'cursorLeave', 'cursorMove', 'cursorDown', 'cursorUp',
        'cursorClick', 'mediaStatusChanged', 'mediaPropertiesChanged', 'mediaPlaybackChanged', 'mediaTimelineChanged', 'mediaThumbnailChanged'];
    let scripts = [], errors = [], shared = {}, scene = null, sceneAPI = null, userProperties = {}, propertyTypes = {}, assets = {}, previousMedia, created = [], isReordered = false, nextID = -1, camera = null, cameraMoved = false,
        cameraKept = false, tweens = [], storage = {screen: {}, global: {}}, keptChanges = new Set(), meshes = [], nextMesh = 1, shortcutsLeft = 0;

    const configured = (_, value) => value && typeof value === 'object' && typeof value.toConfigString === 'function' ? value.toConfigString() : value;
    const nativeDate = Date;
    function ClockDate(...args) {
        if (!new.target) return new nativeDate(world.frame.now).toString();
        return args.length ? new nativeDate(...args) : new nativeDate(world.frame.now);
    }
    ClockDate.now = () => world.frame.now; ClockDate.parse = nativeDate.parse; ClockDate.UTC = nativeDate.UTC; ClockDate.prototype = nativeDate.prototype;

    function report(s, e) { if (errors.length < 64) errors.push({layer: s?.layer?.id ?? 'scene', property: s?.property ?? '', message: String(e).slice(0, 512)}); }
    function within(s, f) {
        const before = world.running;
        world.running = s;
        try { return f(); } catch (e) { report(s, e); return undefined; } finally { world.running = before; }
    }

    // MARK: Constants and events
    class CursorEvent { constructor(world, local) { this.worldPosition = world; this.localPosition = local; } }
    class CameraEvent { static TYPE_PATH_STARTED = 'pathstarted'; static TYPE_PATH_COMPLETED = 'pathcompleted'; static TYPE_ALL_PATHS_COMPLETED = 'allpathscompleted'; static TYPE_CAMERA_ACTIVATED = 'cameraactivated'; static TYPE_CAMERA_DEACTIVATED = 'cameradeactivated'; }
    class AnimationEvent { static LIFECYCLE_ENTER = 'enter'; static LIFECYCLE_EXIT = 'exit'; }
    class MediaStatusEvent {}
    class MediaPlaybackEvent { static PLAYBACK_STOPPED = 0; static PLAYBACK_PLAYING = 1; static PLAYBACK_PAUSED = 2; }
    class MediaPropertiesEvent { static CONTENT_TYPE_UNKNOWN = ''; static CONTENT_TYPE_MUSIC = 'music'; static CONTENT_TYPE_VIDEO = 'video'; static CONTENT_TYPE_IMAGE = 'image'; }
    class MediaThumbnailEvent {}
    class MediaTimelineEvent {}
    class AudioBuffers { constructor(n) { this.left = new Float32Array(n); this.right = new Float32Array(n); this.average = new Float32Array(n); } }
    class CameraTransforms {}
    const names = (prefix, ...list) => Object.fromEntries(list.map(v => [prefix + (Array.isArray(v) ? v[0] : v.toUpperCase()), Array.isArray(v) ? v[1] : v]));
    const sides = ['center', 'top', ['TOP_RIGHT', 'topright'], 'right', ['BOTTOM_RIGHT', 'bottomright'], 'bottom', ['BOTTOM_LEFT', 'bottomleft'], 'left', ['TOP_LEFT', 'topleft']], switched = ['disabled', 'enabled'];
    const constants = {
        ITextLayer: {...names('DEPTH_TEST_', ...switched), ...names('HORIZONTAL_ALIGN_', 'left', 'center', 'right'), ...names('VERTICAL_ALIGN_', 'center', 'top', 'bottom'), ...names('ANCHOR_', 'none', ...sides)},
        IImageLayer: names('ALIGN_', ...sides), ISoundLayer: names('PLAYBACK_', 'loop', 'random', 'single'), ICamera: names('QUEUE_', 'random', 'sequential'),
        ILightLayer: names('TYPE_', ['POINT', 'lpoint'], ['SPOT', 'lspot'], ['TUBE', 'ltube'], ['DIRECTIONAL', 'ldirectional']), IScene: {BEFORE: 'before', AFTER: 'after'},
        IAnimationLayer: names('REQUEST_POLICY_', 'queue', 'force'), IEngineAnimationOptions: names('EASING_', 'linear', ['EASE_IN', 'easeIn'], ['EASE_OUT', 'easeOut'], ['EASE_IN_OUT', 'easeInOut']),
        IMaterial: {...names('BLEND_', 'normal', 'translucent', 'additive', ['ALPHA_TO_COVERAGE', 'alphatocoverage'], 'screen', 'multiply', 'subtractive', 'exclusion', 'lighten', 'darken', ['MODULATE_2X', 'modulate2x'],
            ['NEGATIVE_TINT', 'negativetint'], ['INVERSE_MULTIPLY', 'inversemultiply'], ['MODULATED_ADDITIVE', 'modulatedadditive']), ...names('COLOR_WRITE_', ...switched), ...names('DEPTH_TEST_', ...switched),
            ...names('DEPTH_WRITE_', ...switched), ...names('CULL_', 'normal', ['NO_CULL', 'nocull'])}
    };
    Object.values(constants).forEach(Object.freeze);

    // MARK: Shapes scripts build
    class IModelData {
        static POSITION = 'position'; static NORMAL = 'normal'; static UV = 'uv'; static UV_VEC4 = 'uvVec4'; static TANGENT_SIGNED = 'tangentSigned'; static COLOR = 'color';
        toConfigString() { return this.token; }
        applyData(shapes) { sendMesh(this, shapes); }
        replaceData(shapes) { if (world.running?.hook === 'update') throw new Error('replaceData cannot be used in update()'); sendMesh(this, shapes); }
    }
    function sendMesh(handle, shapes) {
        const list = (Array.isArray(shapes) ? shapes : [shapes]).slice(0, 64);
        handle.shapes = list.map((shape, i) => Object.assign({}, handle.shapes?.[i], shape));
        const bytes = (v, Kind) => native.encode(v instanceof ArrayBuffer ? v : ArrayBuffer.isView(v) && v instanceof Kind ? v : Kind.from(v || []));
        meshes = meshes.filter(m => m.token !== handle.token);
        meshes.push({token: handle.token, shapes: handle.shapes.map(shape => ({format: shape.vertexFormat || ['position'], material: String(shape.material || ''),
            vertices: bytes(shape.vertexBuffer, Float32Array), indices: bytes(shape.indexBuffer, Uint32Array)}))});
    }

    // MARK: The scene
    const freeID = () => nextID--;
    function place(l, index) {
        const from = world.layers.indexOf(l), own = world.running?.layer;
        if (index === undefined) return;
        if (index === 'before' || index === 'after') { if (!own || own === l) return; world.layers.splice(from, 1); index = world.layers.indexOf(own) + (index === 'after' ? 1 : 0); }
        else { if (!Number.isFinite(index)) return; world.layers.splice(from, 1); if (index < 0) index = world.layers.length; }
        world.layers.splice(Math.max(0, Math.min(world.layers.length, Math.floor(index))), 0, l);
    }
    /// Layers a script adds are described to the host, which loads their files; scripts never see a path resolved.
    function createLayer(asset, index, copied) {
        if (world.layers.length >= 4096) return null;
        let object;
        if (asset === undefined) object = {image: 'models/util/solidlayer.json'};
        else if (asset instanceof IModelData) object = {model: asset.token};
        else if (typeof asset === 'string') {
            const kind = /\.mdl$/i.test(asset) ? 'model' : /\.(ogg|mp3|wav|flac)$/i.test(asset) ? 'sound' : asset.startsWith('particles/') ? 'particle' : asset.startsWith('materials/') ? 'sprite' : 'image';
            object = {[kind]: kind === 'sound' ? [asset] : asset};
        } else if (asset && typeof asset === 'object') object = JSON.parse(JSON.stringify(asset, configured));
        else return null;
        if (!object) return null;
        const kind = ['model', 'particle', 'image', 'sprite', 'text', 'light', 'sound', 'camera', 'shape'].find(k => object[k] !== undefined) ?? 'group';
        if (kind === 'sound' && typeof object.sound === 'string') object.sound = [object.sound];
        delete object.id;
        object.origin ??= '0 0 0';
        const values = {};
        for (const key in object) { const v = object[key]; values[key] = v && typeof v === 'object' && !Array.isArray(v) && 'value' in v ? v.value : v; }
        if (typeof values.text !== 'string' && kind === 'text') values.text = String(values.text ?? '');
        if (values.angles !== undefined) values.angles = new Vec3(values.angles).multiply(180 / Math.PI);
        const parent = typeof object.parent === 'number' ? byID(object.parent) : undefined, known = copied ? {effects: copied.effects, materials: copied.materials, tracks: copied.tracks, size: copied.size} : assets[object[kind]] || {};
        if (parent) object.parent = parent.id; else delete object.parent;
        let size = known.size;
        if (kind === 'image' || kind === 'shape') {
            const given = values.size === undefined ? undefined : new Vec2(values.size);
            size = given?.isFinite() ? [given.x, given.y] : kind === 'shape' ? [world.canvas.y, world.canvas.y] : size || [1, 1];
        }
        const l = objects.makeLayer(Object.assign({}, known, {id: freeID(), size, kind, name: String(object.name ?? ''), values, parent: parent?.id, attachment: object.attachment, config: object}));
        world.layers.push(l); created.push({id: l.id, object}); isReordered = true;
        place(l, index);
        l.isCopy = !!copied; l.source = object;
        startOwn(l, object);
        return l.api;
    }
    /// The scripts on a new layer's own values start with it, before the host has seen it.
    function startOwn(l, object) {
        const list = [];
        for (const property of Object.keys(object).sort()) {
            const item = object[property];
            if (!item || typeof item !== 'object' || typeof item.script !== 'string') continue;
            const properties = {}, given = item.scriptproperties || {};
            for (const key in given) { const v = given[key], isBound = v && typeof v === 'object' && 'value' in v; properties[key] = isBound ? typeof v.user === 'string' && v.user in userProperties ? userProperties[v.user] : v.value : v; }
            list.push(compile({key: null, property, source: item.script, properties}, l, l));
        }
        if (!list.length) return;
        scripts.push(...list);
        const before = world.running;
        start(list, language);
        world.running = before;
    }
    /// A layer with everything that hangs on it, set in behind the last of them.
    function copyLayer(l, parent, place = {at: undefined}) {
        const object = JSON.parse(JSON.stringify(l.source ?? l.config, configured)), types = objects.tables[l.kind];
        for (const key in types) if (key in object || l.values[key] !== undefined && JSON.stringify(l.values[key]) !== JSON.stringify(types[key][1])) {
            const value = key === 'angles' ? l.values.angles.multiply(Math.PI / 180).toString() : isVector(l.values[key]) ? l.values[key].toString() : l.values[key], was = object[key];
            object[key] = was && typeof was === 'object' && !Array.isArray(was) && (was.script !== undefined || was.animation !== undefined) ? Object.assign(was, {value}) : value;
        }
        delete object.parent;
        if (parent !== null) object.parent = parent;
        const children = world.layers.filter(other => other.parent === l.id), own = l.id + '/', named = id => typeof id === 'string' && (id === String(l.id) || id.startsWith(own)) ? nextID + id.slice(String(l.id).length) : id;
        if (place.at === undefined) {
            const family = [l];
            for (let i = 0; i < family.length; i++) for (const other of world.layers) if (other.parent === family[i].id && !family.includes(other)) family.push(other);
            place.at = Math.max(...family.map(f => world.layers.indexOf(f))) + 1;
        }
        const again = items => (items || []).map(item => Object.assign({}, item, {id: named(item.id), scripts: undefined}, item.materials ? {materials: again(item.materials)} : {}));
        const made = createLayer(object, place.at++, {effects: again(l.raw.effects), materials: again(l.raw.materials), tracks: again(l.raw.tracks), size: l.size});
        if (!made) return null;
        // What scripts changed on it so far goes along.
        const to = of(made), match = (a, b) => { for (const key in b.types) if (JSON.stringify(a.values[key]) !== JSON.stringify(b.values[key])) { b.values[key] = a.values[key]; b.dirty.add(key); } };
        l.effects.forEach((e, i) => { const o = to.effects[i]; if (o) { match(e, o); e.materials.forEach((m, n) => { if (o.materials[n]) match(m, o.materials[n]); }); } });
        l.materials.forEach((m, i) => { if (to.materials[i]) match(m, to.materials[i]); });
        for (const child of children) copyLayer(child, to.id, place);
        return made;
    }
    function removeLeaving() {
        for (const l of world.leaving) {
            for (const s of scripts) if (s.layer === l) invoke(s, 'destroy');
            scripts = scripts.filter(s => s.layer !== l);
            tweens = tweens.filter(t => t.script?.layer !== l);
            for (const child of world.layers) if (child.parent === l.id) { child.parent = null; child.attachment = null; objects.tell(child, 'parent', 'none'); objects.tell(child, 'attachment', 'none'); }
            objects.bury(l);
            world.commands.push({id: l.id, action: 'destroy'});
        }
        world.leaving = [];
    }
    function getCameraTransforms() {
        const c = cameraKept && camera || world.live.camera || camera || {eye: [0, 0, 1], center: [0, 0, 0], up: [0, 1, 0]};
        return Object.assign(new CameraTransforms(), {eye: new Vec3(...c.eye), center: new Vec3(...c.center), up: new Vec3(...c.up), zoom: c.zoom ?? 1});
    }
    class Scene {
        getAnimation(name) { return objects.animation(scene, name); }
        getLayer(name) { return name === undefined ? undefined : layerOf(name)?.api ?? null; }
        getLayerByID(id) { return typeof id === 'string' ? world.layers.find(l => String(l.id) === id)?.api ?? null : null; }
        getLayerCount() { return world.layers.length; }
        enumerateLayers() { return world.layers.map(l => l.api); }
        getLayerIndex(layer) { const l = layerOf(layer); return l ? world.layers.indexOf(l) : -1; }
        sortLayer(layer, index) { const l = layerOf(layer); if (!l || !Number.isFinite(index)) return false; place(l, index); isReordered = true; return true; }
        createLayer(configuration, index) { return createLayer(configuration, index); }
        duplicateLayer(layer) { const l = layerOf(layer); return (l?.source ?? l?.config) && world.layers.includes(l) ? copyLayer(l, l.parent) : null; }
        destroyLayer(layer) { const l = layerOf(layer); if (!l) return false; if (!world.leaving.includes(l)) { world.layers = world.layers.filter(other => other !== l); world.leaving.push(l); isReordered = true; } return true; }
        getInitialLayerConfig(layer) { const l = layerOf(layer); if (!l) return null; const copy = JSON.parse(JSON.stringify(l.config || {})); delete copy.id; return copy; }
        getActiveCamera() { const l = world.lastCamera; return l && world.layers.includes(l) && objects.isShown(l) ? l.api : null; }
        setActiveCamera(value) {
            const l = value === null || value === undefined ? null : layerOf(value);
            if (l === undefined || l && (l.kind !== 'camera' || !objects.isShown(l))) return false;
            world.chosenCamera = l ? l.id : null;
            scene.values.activecamera = world.chosenCamera; scene.dirty.add('activecamera');
            return true;
        }
        getCameraTransforms() { return getCameraTransforms(); }
        /// Where layers that are drawn in depth see a flat scene from.
        getPerspectiveCanvas() {
            const {x, y} = world.canvas, distance = y / 2 / Math.tan(scene.values.perspectiveoverridefov * Math.PI / 360);
            return {eye: new Vec3(x / 2, y / 2, distance), distance, bottomLeft: new Vec3(0, 0, 0), bottomRight: new Vec3(x, 0, 0), topLeft: new Vec3(0, y, 0)};
        }
        setCameraTransforms(given) {
            if (!given || typeof given !== 'object') return false;
            const next = getCameraTransforms();
            for (const key of ['eye', 'center', 'up']) if (given[key] instanceof Vec3) { if (!given[key].isFinite()) return false; next[key] = given[key].copy(); }
            camera = {eye: plain(next.eye), center: plain(next.center), up: plain(next.up), zoom: Number.isFinite(given?.zoom) ? given.zoom : next.zoom};
            cameraMoved = cameraKept = true;
            return true;
        }
        createModelData(configuration) {
            const handle = Object.assign(new IModelData(), {token: '$mesh' + nextMesh++});
            sendMesh(handle, configuration?.shapes ?? configuration);
            return handle;
        }
        destroyModelData(handle) { meshes = meshes.filter(m => m.token !== handle?.token); if (handle?.token) meshes.push({token: handle.token, shapes: null}); }
    }
    objects.accessors(Scene.prototype, objects.sceneTypes);
    // While a script is only being read, the scene is out of its reach.
    function guarded(target) {
        const refuse = (key, how) => { if (world.running?.isLoading) throw new SyntaxError(key + ' cannot be ' + how + ' from global scope.'); };
        for (const [key, own] of Object.entries(Object.getOwnPropertyDescriptors(target))) {
            if (key === 'constructor' || !own.configurable) continue;
            if (own.get) Object.defineProperty(target, key, Object.assign({}, own, {get() { refuse(key, 'accessed'); return own.get.call(this); }, set: own.set && function(value) { refuse(key, 'accessed'); own.set.call(this, value); }}));
            else if (typeof own.value === 'function') Object.defineProperty(target, key, Object.assign({}, own, {value(...list) { refuse(key, 'called'); return own.value.apply(this, list); }}));
        }
    }
    guarded(Scene.prototype);

    // MARK: Moving a value over time
    const easings = {linear: t => t, easeIn: t => t * t, easeOut: t => t * (2 - t), easeInOut: t => t < 0.5 ? 2 * t * t : 1 - 2 * (1 - t) * (1 - t)};
    const span = (options, keys, fallback) => {
        for (const [key, scale] of keys) if (options[key] !== undefined) {
            const n = options[key] * scale;
            if (typeof options[key] !== 'number' || !Number.isFinite(n) || n < 0) throw new RangeError('Invalid ' + key);
            return n;
        }
        if (fallback === undefined) throw new TypeError('An animation needs a duration');
        return fallback;
    };
    function animate(object, property, ...rest) {
        const s = world.running;
        if (!s || s.isLoading) throw new TypeError('engine.animate must be called from a running script event or callback.');
        const options = rest.pop(), to = rest.pop(), from = rest.pop(), isFree = typeof object === 'function';
        if (!options || typeof options !== 'object') throw new TypeError('An animation needs options');
        if (to === undefined || typeof to !== 'number' && !isVector(to)) throw new TypeError('Only numbers and vectors can be animated');
        const copy = v => isVector(v) ? v.copy() : v, alike = (a, b) => typeof a === 'number' ? typeof b === 'number' : isVector(a) && a.constructor === b.constructor;
        if (from !== undefined && !alike(from, to)) throw new TypeError('Both ends of an animation have to be of the same kind');
        const ease = easings[options.easing ?? 'linear'];
        if (!ease) throw new TypeError('Unknown easing');
        const t = {script: s, object, property, to: copy(to), from: from === undefined ? undefined : copy(from), ease, thens: [], state: 'waiting',
            length: span(options, [['milliseconds', 0.001], ['seconds', 1], ['duration', 0.001]]), start: world.frame.time + span(options, [['delaymilliseconds', 0.001], ['delayseconds', 1], ['delay', 0.001]], 0),
            get: isFree ? object : () => object[property], set: isFree ? property : v => { object[property] = v; }};
        const end = (state, callbacks) => { t.state = state; for (const f of callbacks) if (typeof f === 'function') world.later.push({script: s, f}); };
        t.cancel = () => { if (t.state !== 'waiting' && t.state !== 'running') return false; end('cancelled', [options.onCancelled]); return true; };
        t.finish = () => end('done', [options.onComplete, ...t.thens]);
        t.begin = () => {
            t.state = 'running';
            if (t.from === undefined) t.from = copy(t.get()); else t.set(copy(t.from));
            if (!alike(t.from, t.to)) throw new TypeError('Both ends of an animation have to be of the same kind');
        };
        if (!isFree) for (const other of tweens) if (other.object === object && other.property === property) other.cancel();
        tweens = tweens.filter(other => other.state === 'waiting' || other.state === 'running');
        if (tweens.length >= 4096) throw new Error('Too many animations');
        if (t.start <= world.frame.time) t.begin();
        tweens.push(t);
        const handle = () => t.cancel();
        handle.then = callback => { if (typeof callback === 'function') { if (t.state === 'done') world.later.push({script: s, f: callback}); else if (t.state !== 'cancelled') t.thens.push(callback); } return handle; };
        return handle;
    }
    function stepTweens() {
        const time = world.frame.time;
        for (const t of tweens.slice()) {
            if (t.state !== 'waiting' && t.state !== 'running') continue;
            let isFine = false;
            within(t.script, () => {
                if (t.state === 'waiting') { if (time < t.start) { isFine = true; return; } t.begin(); }
                const part = t.length > 0 ? Math.min(1, (time - t.start) / t.length) : 1, amount = t.ease(part);
                t.set(part >= 1 ? (isVector(t.to) ? t.to.copy() : t.to) : typeof t.to === 'number' ? t.from + (t.to - t.from) * amount : t.from.mix(t.to, amount));
                if (part >= 1) t.finish();
                isFine = true;
            });
            if (!isFine) t.cancel();
        }
        tweens = tweens.filter(t => t.state === 'waiting' || t.state === 'running');
    }

    // MARK: What scripts keep between starts
    const isGlobal = () => !!world.running?.isLoading, place_ = location => location === 'global' ? 'global' : 'screen';
    const allowed = (name, key) => { if (isGlobal()) throw new SyntaxError('LocalStorage' + name + ' cannot be called from global scope.'); if (key !== undefined && typeof key[0] !== 'string') throw new SyntaxError('LocalStorage' + name + ' key not a string.'); };
    const bytes = text => { let n = 0; for (const c of text) { const code = c.codePointAt(0); n += code < 0x80 ? 1 : code < 0x800 ? 2 : code < 0x10000 ? 3 : 4; } return n; };
    const localStorage = Object.freeze({
        LOCATION_GLOBAL: 'global', LOCATION_SCREEN: 'screen',
        set(key, value, location) {
            allowed('Set', [key]);
            const where = place_(location), text = JSON.stringify(value);
            if (text === undefined) return this.delete(key, location);
            let total = bytes(text);
            for (const other in storage[where]) if (other !== String(key)) total += bytes(storage[where][other]);
            if (total > 100000) throw new SyntaxError('LocalStorageSet failed, possibly out of memory.');
            storage[where][String(key)] = text; keptChanges.add(where);
        },
        get(key, location) { allowed('Get', [key]); const text = storage[place_(location)][String(key)]; return text === undefined ? undefined : JSON.parse(text); },
        delete(key, location) { allowed('Delete', [key]); const where = place_(location); if (!Object.hasOwn(storage[where], String(key))) return false; delete storage[where][String(key)]; keptChanges.add(where); return true; },
        clear(location) { allowed('Clear'); const where = place_(location); storage[where] = {}; keptChanges.add(where); return true; }
    });
    const stored = list => Object.assign(Object.create(null), list);

    // MARK: Loading a script
    /// Splits a script into words, so that its module syntax can be found without touching texts and comments.
    function tokens(source) {
        const result = [], beforePattern = /^(?:[=(,:;!&|?{}[+\-*%~^<>]|return|typeof|case|in|of|delete|void|throw|new|else|do|yield|await|=>)$/;
        const text = i => {
            const quote = source[i++];
            while (i < source.length) {
                if (source[i] === '\\') { i += 2; continue; }
                if (quote === '`' && source[i] === '$' && source[i + 1] === '{') { i = code(i + 2); continue; }
                if (source[i++] === quote) break;
            }
            return i;
        };
        /// To the bracket that closes a part of a template.
        const code = i => {
            for (let depth = 1; i < source.length;) {
                const c = source[i];
                if (c === '"' || c === "'" || c === '`') { i = text(i); continue; }
                i++;
                if (c === '{') depth++; else if (c === '}' && --depth === 0) break;
            }
            return i;
        };
        for (let i = 0; i < source.length;) {
            const start = i, c = source[i], last = result[result.length - 1];
            if (/\s/.test(c)) { i++; continue; }
            if (c === '/' && source[i + 1] === '/') { i = source.indexOf('\n', i + 2); if (i < 0) break; continue; }
            if (c === '/' && source[i + 1] === '*') { const end = source.indexOf('*/', i + 2); if (end < 0) throw new SyntaxError('Unclosed comment'); i = end + 2; continue; }
            if (c === '"' || c === "'" || c === '`') { i = text(i); result.push({value: source.slice(start, i), start, end: i, isText: true}); continue; }
            if (c === '/' && (!last || !last.isText && beforePattern.test(last.value))) {
                let isSet = false;
                for (i++; i < source.length && source[i] !== '\n'; i++) {
                    if (source[i] === '\\') { i++; continue; }
                    if (source[i] === '[') isSet = true; else if (source[i] === ']') isSet = false; else if (source[i] === '/' && !isSet) { i++; break; }
                }
                result.push({value: '/', start, end: i, isText: true});
                continue;
            }
            if (/[\p{ID_Start}$_]/u.test(c)) { i++; while (i < source.length && /[\p{ID_Continue}$]/u.test(source[i])) i++; } else i++;
            result.push({value: source.slice(start, i), start, end: i});
        }
        return result;
    }
    /// The script as a plain function body, and what it exports under which name.
    function unwrap(source) {
        const list = tokens(source), edits = [], exports = {};
        const name = /^[\p{ID_Start}$_][\p{ID_Continue}$]*$/u;
        let depth = 0;
        for (let i = 0; i < list.length; i++) {
            const word = list[i];
            if (word.isText) continue;
            if (word.value === '}' || word.value === ')' || word.value === ']') depth--;
            if (word.value === '{' || word.value === '(' || word.value === '[') depth++;
            if (depth !== 0 || list[i - 1]?.value === '.') continue;
            if (word.value === 'export') {
                const next = list[i + 1];
                if (next?.value === '{') {
                    let end = i + 2;
                    while (end < list.length && list[end].value !== '}') end++;
                    for (let k = i + 2; k < end; k++) if (name.test(list[k].value)) { const isRenamed = list[k + 1]?.value === 'as'; exports[list[isRenamed ? k + 2 : k].value] = list[k].value; if (isRenamed) k += 2; }
                    edits.push([word.start, list[end].end, '']); i = end;
                    continue;
                }
                if (next?.value === 'default') { edits.push([word.start, next.end, ['function', 'class', 'async'].includes(list[i + 2]?.value) && name.test(list[i + 3]?.value) ? '' : 'const __default=']); continue; }
                if (!['function', 'const', 'let', 'var', 'class', 'async'].includes(next?.value)) throw new SyntaxError('Unsupported export syntax');
                edits.push([word.start, word.end, '']);
                if (['const', 'let', 'var'].includes(next.value)) {
                    // Every name of `export let a = 1, b = 2`.
                    for (let k = i + 2, inside = 0, isName = true; k < list.length; k++) {
                        const v = list[k];
                        if (!v.isText && inside === 0 && (v.value === ';' || k > i + 2 && ['export', 'function', 'const', 'let', 'var', 'import', 'class'].includes(v.value))) break;
                        if (v.isText) continue;
                        if ('{(['.includes(v.value)) inside++; else if ('})]'.includes(v.value)) inside--;
                        else if (inside === 0 && isName && name.test(v.value)) { exports[v.value] = v.value; isName = false; } else if (inside === 0 && v.value === ',') isName = true;
                    }
                } else {
                    const own = list.slice(i + 2, i + 5).find(v => name.test(v.value) && v.value !== 'function');
                    if (own) exports[own.value] = own.value;
                }
            }
            if (word.value === 'import' && list[i + 1]?.value !== '(' && list[i + 1]?.value !== '.') {
                let end = i + 1;
                while (end < list.length && !list[end].isText) end++;
                if (end === list.length) throw new SyntaxError('Unsupported import syntax');
                const from = list[end].value.slice(1, -1);
                if (!Object.hasOwn(modules, from)) throw new Error('Unsupported module: ' + from);
                const body = source.slice(list[i + 1].start, list[end].start).trim(), parts = [];
                let left = body.replace(/\s*from$/, '');
                const all = left.match(/\*\s*as\s+([\w$]+)/), some = left.match(/\{([^}]*)\}/);
                if (all) { parts.push(`${all[1]}=__modules.${from}`); left = left.replace(all[0], ''); }
                if (some) { parts.push(`{${some[1].replace(/\s+as\s+/g, ':')}}=__modules.${from}`); left = left.replace(some[0], ''); }
                left = left.replace(/,/g, '').trim();
                if (left) { if (!name.test(left)) throw new SyntaxError('Unsupported import syntax'); parts.push(`${left}=__modules.${from}`); }
                if (list[end + 1]?.value === ';') end++;
                edits.push([list[i].start, list[end].end, parts.length ? `const ${parts.join(',')};` : '']); i = end;
            }
        }
        for (const [start, end, text] of edits.reverse()) source = source.slice(0, start) + text + source.slice(end);
        return {source, exports};
    }
    function createScriptProperties() {
        const values = {};
        let order = 0;
        const add = (options, value, more) => { values[options.name] = value; values[options.name + '_config'] = Object.assign({order: order++, label: options.label}, more); return builder; };
        const builder = {
            addSlider: o => add(o, o.value, {min: o.min, max: o.max, mode: o.integer === true ? 'int' : undefined}), addCheckbox: o => add(o, o.value), addText: o => add(o, o.value),
            addCombo: o => add(o, o.options[0].value, {options: o.options, mode: 'combo'}), addColor: o => add(o, o.value), finish: () => values
        };
        return builder;
    }
    /// What the user chose for a script's own settings.
    function applyProperties(own, given) {
        if (!own || typeof own !== 'object') return;
        for (const key in given) if (Object.hasOwn(own, key)) own[key] = own[key] instanceof Vec3 ? new Vec3(given[key]) : given[key];
    }
    function converted(properties) {
        const result = {};
        for (const key in properties) {
            const value = properties[key], type = propertyTypes[key];
            result[key] = type === 'color' || type === undefined && typeof value === 'string' && /^\s*\d*\.?\d+(\s+\d*\.?\d+){2}\s*$/.test(value) ? new Vec3(String(value).trim())
                : type === 'usershortcut' ? Object.assign({type, isbound: !!value?.isbound}, value?.isbound ? {commandtype: value.commandtype, file: value.file} : {}) : value;
        }
        return result;
    }
    const environment = ['Vec2', 'Vec3', 'Vec4', 'Mat3', 'Mat4', 'engine', 'input', 'thisLayer', 'thisObject', 'thisScene', 'shared', 'Date', 'console', 'localStorage', 'createScriptProperties', '__modules',
        'CursorEvent', 'CameraEvent', 'AnimationEvent', 'MediaStatusEvent', 'MediaPlaybackEvent', 'MediaPropertiesEvent', 'MediaThumbnailEvent', 'MediaTimelineEvent', 'AudioBuffers', 'CameraTransforms', 'IModelData', ...Object.keys(constants)];
    const quiet = () => {}, silence = Object.freeze({log: quiet, info: quiet, warn: quiet, debug: quiet, error: (...list) => report(world.running, list.map(String).join(' '))});
    function compile(raw, layer, target, targetAPI = target.api) {
        const s = {key: raw.key, property: raw.property, layer, of: target, target: targetAPI, hooks: {}, off: new Set(), buffers: [], timers: [], isLoading: true, hook: ''};
        const device = {isRunningInEditor: false, isDesktopDevice: true, isMobileDevice: false, isWallpaper: true, isScreensaver: false};
        const engine = {AUDIO_RESOLUTION_16: 16, AUDIO_RESOLUTION_32: 32, AUDIO_RESOLUTION_64: 64,
            isPortrait: () => world.frame.screen[1] > world.frame.screen[0], isLandscape: () => world.frame.screen[0] >= world.frame.screen[1],
            registerAsset: path => { if (!s.isLoading) throw new SyntaxError('registerAsset can only be called from global scope.'); return typeof path === 'string' ? path : null; }, animate,
            registerAudioBuffers(n = 16) { if (!s.isLoading) throw new SyntaxError('registerAudioBuffers can only be called from global scope.'); n = Number(n); if (![16, 32, 64].includes(n)) throw new SyntaxError('Resolution must be either 16, 32 or 64.'); const b = new AudioBuffers(n); s.buffers.push(b); feedAudio(s); return b; },
            setTimeout: (f, ms = 0) => timer('setTimeout', f, Number(ms) || 0, false), setInterval: (f, ms) => typeof ms === 'number' && ms > 0 ? timer('setInterval', f, ms, true) : (mustRun('setInterval'), null),
            openUserShortcut(name) {
                if (!['cursorClick', 'cursorDown', 'cursorUp'].includes(s.hook)) throw new SyntaxError('Cannot execute user command outside of cursor callbacks.');
                if (typeof name !== 'string') return false;
                // One press of the button opens one thing, whichever script asks first.
                if (shortcutsLeft < 1) throw new SyntaxError('Cannot execute more than one user command per cursor click.');
                shortcutsLeft--;
                if (!Object.hasOwn(userProperties, name) || propertyTypes[name] !== 'usershortcut' || !userProperties[name]?.isbound) return false;
                world.commands.push({id: 0, action: 'shortcut', name});
                return true;
            },
            isObjectValid(object) {
                if (object === sceneAPI) return true;
                const r = object && typeof object === 'object' ? of(object) : undefined;
                return !!r && r.isAlive && (world.layers.includes(r.layer ?? r) || world.leaving.includes(r.layer ?? r));
            }};
        for (const key of Object.keys(engine)) if (key.startsWith('AUDIO')) Object.defineProperty(engine, key, {enumerable: false});
        for (const key in device) engine[key] = () => device[key];
        const read = {runtime: () => world.frame.time % 432000, frametime: () => world.frame.frameTime, timeOfDay: () => world.frame.timeOfDay, screenResolution: () => new Vec2(...world.frame.screen),
            canvasSize: () => world.isPerspective ? new Vec2(0, 0) : world.canvas.copy(), userProperties: () => userProperties};
        for (const key in read) Object.defineProperty(engine, key, {enumerable: true, get: () => { if (s.isLoading) throw new SyntaxError(key + ' cannot be accessed from global scope.'); return read[key](); }});
        const mustRun = name => { if (s.isLoading) throw new SyntaxError(name + ' cannot be called from global scope.'); };
        function timer(name, f, ms, isRepeated) {
            mustRun(name);
            if (typeof f !== 'function') return null;
            if (s.timers.length >= 1024) throw new Error('Too many timers');
            const t = {f, delay: Math.max(0, ms) / 1000, next: world.frame.time + Math.max(0, ms) / 1000, isRepeated, isOver: false};
            s.timers.push(t);
            return () => { t.isOver = true; };
        }
        const input = {};
        Object.defineProperties(input, {cursorWorldPosition: {configurable: true, enumerable: true, get: () => pointed(world.frame.cursor)}, cursorScreenPosition: {configurable: true, enumerable: true, get: () => new Vec2(...world.frame.cursorScreen)}, cursorLeftDown: {configurable: true, enumerable: true, get: () => !!world.frame.leftDown}});
        guarded(input);
        within(s, () => {
            const {source, exports} = unwrap(raw.source);
            const wanted = [...hookNames, 'scriptProperties'].filter(k => Object.hasOwn(exports, k)).map(k => k + ':' + exports[k]);
            const factory = new Function(...environment, `'use strict';\n${source}\n;return {${[...wanted, '__bind: (layer, object) => { thisLayer = layer; thisObject = object; }'].join(',')}};`);
            const given = Object.assign({Vec2, Vec3, Vec4, Mat3, Mat4, engine, input, thisLayer: null, thisObject: null, thisScene: sceneAPI, shared, Date: ClockDate, console: silence, localStorage, createScriptProperties, __modules: modules,
                CursorEvent, CameraEvent, AnimationEvent, MediaStatusEvent, MediaPlaybackEvent, MediaPropertiesEvent, MediaThumbnailEvent, MediaTimelineEvent, AudioBuffers, CameraTransforms, IModelData}, constants);
            const made = factory(...environment.map(k => given[k]));
            made.__bind(layer?.api, targetAPI);
            s.properties = made.scriptProperties;
            applyProperties(s.properties, raw.properties);
            for (const key of hookNames) if (typeof made[key] === 'function') s.hooks[key] = made[key];
        });
        s.isLoading = false;
        s.followsCursor = hookNames.some(k => k.startsWith('cursor') && s.hooks[k]);
        return s;
    }

    // MARK: Running scripts
    /// A function that fails is not called again; the rest of its script goes on.
    function invoke(s, name, event, setsValue = false) {
        const f = s.hooks[name];
        if (!f || s.off.has(name) || name === 'update' && world.leaving.includes(s.layer)) return;
        const before = world.running;
        world.running = s; s.hook = name;
        try {
            const value = () => s.target[s.property];
            const result = name === 'init' || name === 'update' ? f(value()) : setsValue ? f(event, value()) : f(event);
            if (setsValue && result !== undefined && result !== null) s.target[s.property] = result;
        } catch (e) { s.off.add(name); report(s, e); } finally { world.running = before; s.hook = ''; }
    }
    function dispatch() {
        for (let round = 0; world.later.length && round < 16; round++) {
            const now = world.later;
            world.later = [];
            for (const item of now) {
                if (item.f) { if (!item.script?.layer || world.layers.includes(item.script.layer)) within(item.script, item.f); continue; }
                const Kind = item.name === 'cameraEvent' ? CameraEvent : AnimationEvent;
                for (const s of scripts) if (s.layer === item.layer) invoke(s, item.name, Object.assign(new Kind(), {name: item.event.name, frame: item.event.frame}, item.event), true);
            }
        }
    }
    function feedAudio(s) {
        const {audioLeft = [], audioRight = []} = world.frame;
        for (const b of s.buffers) for (let i = 0, n = b.left.length, step = 64 / n; i < n; i++) {
            let left = 0, right = 0, average = 0;
            for (let j = i * step; j < (i + 1) * step; j++) {
                const a = audioLeft[j] || 0, c = audioRight[j] || 0;
                left = Math.max(left, a); right = Math.max(right, c); average = Math.max(average, (a + c) / 2);
            }
            b.left[i] = left; b.right[i] = right; b.average[i] = average;
        }
    }

    // MARK: The pointer
    /// The line behind a point of the picture, as where it starts and where it goes.
    function sight(cursor) {
        const c = world.live.camera || camera || {eye: [0, 0, 1], center: [0, 0, 0], up: [0, 1, 0]};
        if (!world.isPerspective) { const at = pointed(cursor); return {from: new Vec3(at.x, at.y, 1e5), along: new Vec3(0, 0, -1), reach: 1e5}; }
        const eye = new Vec3(...c.eye), ahead = new Vec3(...c.center).subtract(eye), side = ahead.cross(new Vec3(...c.up)).normalize(), forward = ahead.normalize(), above = side.cross(forward);
        const tall = Math.tan((c.fov ?? 50) * Math.PI / 360), wide = tall * world.canvas.x / world.canvas.y;
        const along = forward.add(side.multiply((cursor[0] / world.canvas.x * 2 - 1) * wide)).add(above.multiply((cursor[1] / world.canvas.y * 2 - 1) * tall)).normalize();
        return {from: eye, along, reach: ahead.length()};
    }
    function pointed(cursor) {
        if (!world.isPerspective) {
            const [x, y, rx, ry, ux, uy, zoom] = world.live.camera?.flat || [0, 0, 1, 0, 0, 1, 1];
            const across = world.canvas.x / 2 + (cursor[0] - world.canvas.x / 2) / zoom, up = world.canvas.y / 2 + (cursor[1] - world.canvas.y / 2) / zoom;
            return new Vec3(x + rx * across + ux * up, y + ry * across + uy * up, 0);
        }
        const line = sight(cursor);
        return line.from.add(line.along.multiply(line.reach));
    }
    function touch(l, line) {
        const back = objects.placed(l).inverse(), from = back.transformPoint(line.from), along = back.transformDirection(line.along), way = -from.z / along.z;
        const at = new Vec3(from.x + along.x * way, from.y + along.y * way, 0), size = objects.sizeOf(l), center = objects.middle(l, size);
        return {at, isOver: way >= 0 && Math.abs(at.x - center.x) <= size.x / 2 && Math.abs(at.y - center.y) <= size.y / 2};
    }
    function followPointer() {
        const listeners = scripts.filter(s => s.followsCursor && s.layer);
        if (!listeners.length) return;
        const moments = (Array.isArray(world.frame.cursorEvents) ? world.frame.cursorEvents : []).slice(0, 64).map(e => Object.assign({}, world.frame, e, {cursorMoved: false}));
        moments.push(moments.length ? Object.assign({}, world.frame, {down: false, up: false}) : world.frame);
        for (const moment of moments) {
            const line = sight(moment.cursor), at = pointed(moment.cursor), isHeld = !moment.up && world.layers.some(l => l.isPressed);
            if (moment.down) shortcutsLeft = 1;
            for (const l of world.layers.slice().reverse()) {
                const own = listeners.filter(s => s.layer === l);
                if (!own.length && !l.values.disablepropagation) continue;
                const hit = touch(l, line), tell = name => { for (const s of own) invoke(s, name, new CursorEvent(at.copy(), hit.at.copy())); };
                // While the button is down only what was pressed hears of the pointer, wherever it goes.
                if (isHeld) { if (l.isPressed && moment.cursorMoved) tell('cursorMove'); continue; }
                const wasPressed = l.isPressed;
                if (hit.isOver && moment.cursorInside && l.values.solid && objects.isShown(l)) {
                    if (!l.isEntered) { l.isEntered = true; tell('cursorEnter'); }
                    if (moment.cursorMoved) tell('cursorMove');
                    if (moment.down) { l.isPressed = true; tell('cursorDown'); }
                    if (moment.up) { tell('cursorUp'); if (wasPressed) tell('cursorClick'); }
                    // What lies behind it does not even hear that the pointer left.
                    if (l.values.disablepropagation) break;
                } else {
                    if (moment.up && wasPressed) tell('cursorUp');
                    if (l.isEntered) { l.isEntered = false; tell('cursorLeave'); }
                }
            }
            if (moment.up) { for (const l of world.layers) l.isPressed = false; shortcutsLeft = 0; }
        }
    }

    // MARK: Music
    function followMedia(list = scripts, isFirst = false) {
        const m = Object.assign({enabled: false, state: 0, title: '', artist: '', subTitle: '', albumTitle: '', albumArtist: '', genres: '', contentType: '', position: 0, duration: 0, hasThumbnail: false, artworkRevision: ''}, world.frame.media || {});
        const old = isFirst ? undefined : previousMedia, changed = (...keys) => !old || keys.some(k => m[k] !== old[k]);
        const make = (Kind, values) => Object.assign(new Kind(), values);
        const each = (name, Kind, values) => { for (const s of list) invoke(s, name, make(Kind, values)); };
        // A script that starts is only told of what there is.
        if (isFirst || changed('enabled')) each('mediaStatusChanged', MediaStatusEvent, {enabled: !!m.enabled});
        if (isFirst ? m.title || m.artist : changed('title', 'artist', 'albumTitle', 'albumArtist', 'subTitle', 'genres', 'contentType')) each('mediaPropertiesChanged', MediaPropertiesEvent,
            {title: m.title, artist: m.artist, subTitle: m.subTitle, albumTitle: m.albumTitle, albumArtist: m.albumArtist, genres: m.genres, contentType: m.contentType || (m.title ? 'music' : '')});
        if (isFirst ? m.hasThumbnail : changed('hasThumbnail', 'artworkRevision')) {
            const colors = {};
            ['primaryColor', 'secondaryColor', 'tertiaryColor', 'textColor', 'highContrastColor'].forEach((k, i) => { colors[k] = (m.artworkColors || [])[i] || [0, 0, 0]; });
            for (const s of list) invoke(s, 'mediaThumbnailChanged', make(MediaThumbnailEvent, Object.assign({hasThumbnail: !!m.hasThumbnail}, Object.fromEntries(Object.entries(colors).map(([k, c]) => [k, new Vec3(...c)])))));
        }
        if (isFirst ? m.state : changed('state')) each('mediaPlaybackChanged', MediaPlaybackEvent, {state: m.state});
        if (isFirst ? m.duration > 0 : changed('position', 'duration')) each('mediaTimelineChanged', MediaTimelineEvent, {position: m.position, duration: m.duration});
        if (!isFirst) previousMedia = m;
    }

    // MARK: Talking with the host
    function setFrame(given) {
        const previous = world.frame;
        const f = world.frame = Object.assign({time: 0, frameTime: 0, now: nativeDate.now(), screen: [1920, 1080], cursor: [0, 0, 0], cursorScreen: [0, 0], cursorInside: false, leftDown: false, audioLeft: [], audioRight: []}, given);
        f.down = !!f.leftDown && !previous.leftDown; f.up = !f.leftDown && !!previous.leftDown;
        f.cursorMoved = !previous.cursor || previous.cursor[0] !== f.cursor[0] || previous.cursor[1] !== f.cursor[1];
        const d = new nativeDate(f.now);
        f.timeOfDay = (d.getHours() * 3600 + d.getMinutes() * 60 + d.getSeconds() + d.getMilliseconds() / 1000) / 86400;
        if (f.live) world.live = f.live;
        // Sounds that fell silent without a script having said so.
        for (const id of f.silentSounds || []) { const l = byID(id); if (l) l.isPlaying = false; }
    }
    /// The scripts of one layer, each bound to what its value belongs to.
    function scriptsOf(raw, l) {
        const list = [], add = (items, target, api) => { for (const item of items || []) list.push(compile(item, l, target, api)); };
        add(raw.scripts, l);
        if (l.instance) add(raw.instance?.scripts, l.instance);
        const materials = (items, own) => (items || []).forEach((item, i) => add(item.scripts, own[i]));
        (raw.effects || []).forEach((item, i) => { add(item.scripts, l.effects[i]); materials(item.materials, l.effects[i].materials); });
        materials(raw.materials, l.materials);
        (raw.tracks || []).forEach((item, i) => add(item.scripts, l.tracks[i]));
        return list;
    }
    /// A script added while the scene runs hears first what the others know already.
    function start(all, language) {
        // Layers made meanwhile start their own.
        const list = all.slice();
        for (const s of list) { feedAudio(s); invoke(s, 'init', undefined, true); }
        for (const s of list) invoke(s, 'applyUserProperties', userProperties);
        for (const s of list) invoke(s, 'applyGeneralSettings', {language});
        followMedia(list, true);
    }
    function answer(isFirst) {
        if (!isFirst) removeLeaving();
        const output = Object.assign(objects.collect(), {errors}), own = objects.changes(scene);
        if (own) output.scene = own.values;
        for (const r of world.loose) { const change = objects.changes(r); if (change) output.objects.push(change); }
        if (world.commands.length) { output.commands = world.commands; world.commands = []; }
        if (cameraMoved) { output.camera = camera; cameraMoved = false; }
        if (created.length) { output.created = created; created = []; }
        if (isReordered) { output.order = world.layers.map(l => l.id); isReordered = false; }
        if (meshes.length) { output.meshes = meshes; meshes = []; }
        if (keptChanges.size) { output.storage = {}; for (const key of keptChanges) output.storage[key] = storage[key]; keptChanges.clear(); }
        return JSON.stringify(output);
    }
    let language = 'en';
    // Settings that every wallpaper has besides its own.
    const general = {alignment: 0, alignmentfliph: false, alignmentposition: 50, alignmentx: 50, alignmenty: 50, alignmentz: 100, rate: 100, volume: 50,
        wcc_amt: 100, wcc_v: '', wec_brs: 50, wec_con: 50, wec_e: false, wec_hue: 50, wec_sa: 50};
    function configure(c) {
        for (const s of scripts) invoke(s, 'destroy');
        objects.forgetClocks(); shortcutsLeft = 0;
        shared = {}; previousMedia = undefined; tweens = []; created = []; isReordered = false; nextID = -1; meshes = []; cameraMoved = cameraKept = false; keptChanges.clear();
        Object.assign(world, {commands: [], later: [], canvas: new Vec2(...c.canvasSize), isPerspective: !!c.isPerspective, chosenCamera: null, lastCamera: undefined, lastFlight: undefined, layers: [], leaving: [], live: world.frame.live || {}});
        camera = c.camera || null; assets = c.assets || {}; propertyTypes = c.propertyTypes || {}; userProperties = Object.assign({schemecolor: new Vec3(0.5)}, general, converted(c.userProperties)); language = c.language || 'en';
        storage = {screen: stored(c.storage?.screen), global: stored(c.storage?.global)};
        scene = objects.makeScene(c.scene?.values, c.scene?.animations);
        sceneAPI = scene.api = new Scene();
        objects.adopt(sceneAPI, scene);
        world.layers = c.layers.map(objects.makeLayer);
        const made = world.layers.slice();
        scripts = [];
        world.loose = (c.objects || []).filter(o => byID(o.layerID)).map(o => objects.loose(o, byID(o.layerID)));
        for (const item of c.scene?.scripts || []) scripts.push(compile(item, undefined, scene));
        c.layers.forEach((raw, i) => scripts.push(...scriptsOf(raw, made[i])));
        world.loose.forEach(r => { for (const item of c.objects.find(o => o.id === r.id).scripts || []) scripts.push(compile(item, r.layer, r)); });
        setFrame(Object.assign({}, world.frame, {frameTime: world.frame.frameTime || 1 / 30}));
        start(scripts, language);
        previousMedia = Object.assign({enabled: false, state: 0, title: '', artist: '', subTitle: '', albumTitle: '', albumArtist: '', genres: '', contentType: '', position: 0, duration: 0, hasThumbnail: false, artworkRevision: ''}, world.frame.media || {});
        followPointer();
        dispatch();
    }
    return function request(json) {
        errors = [];
        const request = JSON.parse(json);
        setFrame(request.frame || {});
        if (request.configure) { configure(request.configure); return answer(true); }
        objects.everyRecord(objects.refresh); objects.refresh(scene);
        // What belongs to layers the scripts made themselves is only known once the host has loaded them.
        for (const raw of request.append || []) {
            const l = byID(raw.id);
            if (!l) continue;
            objects.describe(l, raw);
            const early = scripts.filter(s => s.layer === l && s.key === null);
            for (const s of early) s.key = (raw.scripts || []).find(item => item.property === s.property)?.key ?? null;
            const late = scriptsOf(Object.assign({}, raw, {scripts: (raw.scripts || []).filter(item => !early.some(s => s.key === item.key))}), l);
            scripts.push(...late);
            start(late, language);
        }
        if (request.rebased) {
            const {layers = [], objects: parts = [], scene: general = {}, scripts: given = []} = request.rebased, named = new Map();
            objects.everyRecord(r => named.set(String(r.id), r));
            const assign = (r, values) => { if (r) for (const key in values) if (Object.hasOwn(r.types, key)) objects.set(r, key, values[key], true); };
            for (const item of layers) {
                const l = byID(item.id);
                assign(l, item.values);
                if (l?.instance) assign(l.instance, Object.fromEntries(Object.entries(item.values).filter(([key]) => key.startsWith('instance:')).map(([key, value]) => [key.slice(9), value])));
            }
            for (const item of parts) assign(named.get(item.id), item.values);
            assign(scene, general);
            for (const item of given) for (const s of scripts) if (s.key === item.key) applyProperties(s.properties, item.properties);
        }
        if (request.changed) {
            const changed = converted(request.changed);
            Object.assign(userProperties, changed);
            for (const s of scripts) invoke(s, 'applyUserProperties', changed);
        }
        for (const r of world.loose) r.follow?.();
        followMedia();
        const marks = [];
        for (const l of world.layers) {
            for (const [, p] of l.players) for (const event of p.step()) marks.push({layer: l, name: 'animationEvent', event});
            l.sheet?.step(); l.stepFilm?.();
            objects.stepTracks(l);
            for (const e of l.effects) for (const m of e.materials) for (const [, p] of m.players) p.step();
            for (const m of l.materials) for (const [, p] of m.players) p.step();
            if (l.instance) for (const [, p] of l.instance.players) p.step();
        }
        for (const [, p] of scene.players) p.step();
        objects.stepCameras();
        dispatch();
        stepTweens();
        dispatch();
        for (const s of scripts) {
            feedAudio(s);
            if (request.resized) invoke(s, 'resizeScreen', new Vec2(...world.frame.screen));
        }
        followPointer();
        world.later.push(...marks);
        dispatch();
        for (const s of scripts) {
            for (const t of s.timers.slice()) if (!t.isOver && t.next <= world.frame.time) {
                t.next = world.frame.time + t.delay;
                if (!t.isRepeated) t.isOver = true;
                within(s, t.f);
            }
            s.timers = s.timers.filter(t => !t.isOver);
            invoke(s, 'update', undefined, true);
        }
        dispatch();
        return answer();
    };
})
