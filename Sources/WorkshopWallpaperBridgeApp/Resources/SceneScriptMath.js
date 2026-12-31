// The vectors, matrices and small helpers scripts calculate with. Written from the documented behaviour, not engine source.
(function () {
    'use strict';
    const epsilon = 1e-5, degree = Math.PI / 180;
    // One class for each length, spelled out so that every calculation stays a plain sum.
    function vector(name, axes) {
        const each = f => axes.map(f).join(',');
        const one = f => `return new ${name}(${each(f)});`;
        const pair = (method, f) => `${method}(v){if(typeof v==='number'){${one(k => f('this.' + k, 'v'))}}
            ${one(k => k === 'z' && name === 'Vec3' ? `v.z===undefined?this.z:${f('this.z', 'v.z')}` : f('this.' + k, 'v.' + k))}}`;
        const single = (method, f) => `${method}(){${one(k => f('this.' + k))}}`;
        const sum = f => axes.map(f).join('+');
        return `class ${name}{
            constructor(${axes}){
                if(x===undefined){${axes.map(k => `this.${k}=0;`).join('')}return;}
                if(typeof x==='string'){const p=x.split(' ');${axes.map((k, i) => `this.${k}=parseFloat(p[${i}]);`).join('')}return;}
                if(x!==null&&typeof x==='object'){const v=x;this.x=v.x;this.y=v.y;${axes.slice(2).map(k => `this.${k}=v.${k}===undefined?0:v.${k};`).join('')}return;}
                this.x=x;this.y=typeof y==='number'?y:x;
                ${axes.length > 2 ? "this.z=typeof z==='number'?z:typeof y==='number'?0:x;" : ''}
                ${axes.length > 3 ? "this.w=typeof w==='number'?w:typeof z==='number'?z:typeof y==='number'?0:x;" : ''}
            }
            ${pair('add', (a, b) => `${a}+${b}`)} ${pair('subtract', (a, b) => `${a}-${b}`)}
            ${pair('multiply', (a, b) => `${a}*${b}`)} ${pair('divide', (a, b) => `${a}/${b}`)}
            ${pair('min', (a, b) => `Math.min(${a},${b})`)} ${pair('max', (a, b) => `Math.max(${a},${b})`)}
            ${pair('mod', (a, b) => `${a}-${b}*Math.floor(${a}/${b})`)} ${pair('step', (a, b) => `${a}<${b}?0:1`)}
            ${single('copy', a => a)} ${single('negate', a => '-' + a)} ${single('abs', a => `Math.abs(${a})`)} ${single('sign', a => `Math.sign(${a})`)}
            ${single('round', a => `Math.round(${a})`)} ${single('floor', a => `Math.floor(${a})`)} ${single('ceil', a => `Math.ceil(${a})`)}
            ${single('fract', a => `${a}-Math.floor(${a})`)}
            dot(v){return ${sum(k => `this.${k}*v.${k}`)};}
            lengthSqr(){return ${sum(k => `this.${k}*this.${k}`)};}
            length(){return Math.sqrt(this.lengthSqr());}
            distanceSqr(v){return ${sum(k => `(this.${k}-v.${k})*(this.${k}-v.${k})`)};}
            distance(v){return Math.sqrt(this.distanceSqr(v));}
            normalize(){return this.divide(this.length());}
            equals(v){return v instanceof ${name}&&${axes.map(k => `Math.abs(this.${k}-v.${k})<epsilon`).join('&&')};}
            isFinite(){return ${axes.map(k => `Number.isFinite(this.${k})`).join('&&')};}
            reflect(n){return this.subtract(n.multiply(2*this.dot(n)));}
            project(v){const d=v.lengthSqr();return d===0?new ${name}(${each(() => '0')}):v.multiply(this.dot(v)/d);}
            mix(v,t){const n=typeof t==='number';${one(k => `this.${k}+(v.${k}-this.${k})*(n?t:t.${k})`)}}
            clamp(low,high){return this.min(high).max(low);}
            smoothStep(low,high){const a=typeof low==='number',b=typeof high==='number';${one(k => `ease(a?low:low.${k},b?high:high.${k},this.${k})`)}}
            toString(){return ${axes.map(k => 'this.' + k).join("+' '+")};}
            toConfigString(){return this.toString();}
        }`;
    }
    function ease(low, high, v) { const t = Math.max(0, Math.min(1, (v - low) / (high - low))); return t * t * (3 - 2 * t); }
    const {Vec2, Vec3, Vec4} = new Function('epsilon', 'ease',
        `'use strict';${vector('Vec2', ['x', 'y'])}${vector('Vec3', ['x', 'y', 'z'])}${vector('Vec4', ['x', 'y', 'z', 'w'])}return {Vec2,Vec3,Vec4};`)(epsilon, ease);
    function extend(type, methods) { for (const name of Object.keys(methods)) Object.defineProperty(type.prototype, name, {value: methods[name], writable: true, configurable: true}); }
    function turned(v, angle) { const c = Math.cos(angle * degree), s = Math.sin(angle * degree); return new Vec2(c * v.x - s * v.y, s * v.x + c * v.y); }
    extend(Vec2, {
        perpendicular() { return new Vec2(this.y, -this.x); },
        angle() { return Math.atan2(this.y, this.x) / degree; },
        angleBetween(v) { return Math.atan2(this.x * v.y - this.y * v.x, this.dot(v)) / degree; },
        rotate(angle) { return turned(this, angle); }
    });
    extend(Vec3, {
        cross(v) { return new Vec3(this.y * v.z - this.z * v.y, this.z * v.x - this.x * v.z, this.x * v.y - this.y * v.x); },
        angleBetween(v) { const reach = this.length() * v.length(); return reach === 0 ? 0 : Math.acos(Math.max(-1, Math.min(1, this.dot(v) / reach))) / degree; },
        refract(n, eta) {
            const d = n.dot(this), k = 1 - eta * eta * (1 - d * d);
            return k < 0 ? new Vec3(0, 0, 0) : this.multiply(eta).subtract(n.multiply(eta * d + Math.sqrt(k)));
        },
        toSpherical() {
            const r = this.length();
            return r === 0 ? new Vec3(0, 0, 0) : new Vec3(r, Math.acos(Math.max(-1, Math.min(1, this.y / r))) / degree, Math.atan2(this.z, this.x) / degree);
        }
    });
    Vec3.fromSpherical = (r, theta, phi) => {
        const ring = r * Math.sin(theta * degree);
        return new Vec3(ring * Math.cos(phi * degree), r * Math.cos(theta * degree), ring * Math.sin(phi * degree));
    };

    // Matrices keep their numbers column by column.
    class Matrix {
        constructor(n, given) {
            const count = n * n;
            const own = given instanceof this.constructor ? given.m.slice()
                : Array.isArray(given) && given.length === count ? given.slice()
                : typeof given === 'string' ? given.split(' ').map(parseFloat) : [];
            this.m = own.length === count ? own : Array.from({length: count}, (_, i) => i % (n + 1) === 0 ? 1 : 0);
        }
        get _n() { return this.m.length === 9 ? 3 : 4; }
        _with(f) { const r = new this.constructor(); r.m = this.m.map(f); return r; }
        _column(i) { const n = this._n; return new Vec3(this.m[i * n], this.m[i * n + 1], this.m[i * n + 2]); }
        // This matrix times one that differs from "nothing changes" in its first `columns` columns.
        _times(b) {
            const n = this._n, a = this.m, r = new this.constructor();
            for (let column = 0; column < n; column++) for (let row = 0; row < n; row++) {
                let sum = 0;
                for (let k = 0; k < n; k++) sum += a[k * n + row] * b[column * n + k];
                r.m[column * n + row] = sum;
            }
            return r;
        }
        add(other) { return this._with((v, i) => v + other.m[i]); }
        subtract(other) { return this._with((v, i) => v - other.m[i]); }
        multiply(value) {
            if (typeof value === 'number') return this._with(v => v * value);
            if (value instanceof this.constructor) return this._times(value.m);
            const m = this.m, n = this._n, p = n === 3 ? [value.x, value.y, value.z] : [value.x, value.y, value.z, value.w];
            if (!(value instanceof (n === 3 ? Vec3 : Vec4))) return undefined;
            const out = p.map((_, row) => p.reduce((sum, v, k) => sum + m[k * n + row] * v, 0));
            return n === 3 ? new Vec3(...out) : new Vec4(...out);
        }
        transpose() { const n = this._n, m = this.m; return this._with((_, i) => m[(i % n) * n + Math.floor(i / n)]); }
        // Laplace: the determinant without one row and one column.
        _minor(row, column) {
            const n = this._n, left = [];
            for (let c = 0; c < n; c++) for (let r = 0; r < n; r++) if (c !== column && r !== row) left.push(this.m[c * n + r]);
            if (n === 3) return left[0] * left[3] - left[2] * left[1];
            return left[0] * (left[4] * left[8] - left[7] * left[5]) - left[3] * (left[1] * left[8] - left[7] * left[2]) + left[6] * (left[1] * left[5] - left[4] * left[2]);
        }
        determinant() { let sum = 0; for (let c = 0; c < this._n; c++) sum += (c % 2 ? -1 : 1) * this.m[c * this._n] * this._minor(0, c); return sum; }
        inverse() {
            const n = this._n, scale = 1 / this.determinant();
            return this._with((_, i) => { const column = Math.floor(i / n), row = i % n; return ((row + column) % 2 ? -1 : 1) * this._minor(column, row) * scale; });
        }
        right() { return this._column(0); }
        up() { return this._column(1); }
        forward() { return this._column(2); }
        copy() { return new this.constructor(this); }
        equals(other) { return other instanceof this.constructor && this.m.every((v, i) => Math.abs(v - other.m[i]) < epsilon); }
        toString() { return this.m.join(' '); }
        toConfigString() { return this.toString(); }
    }
    const both = v => typeof v === 'number' ? [v, v, v] : [v.x, v.y, v.z];
    class Mat3 extends Matrix {
        constructor(given) { super(3, given); }
        static identity() { return new Mat3(); }
        static fromTranslation(v) { return new Mat3([1, 0, 0, 0, 1, 0, v.x, v.y, 1]); }
        static fromScale(v) { const [x, y] = both(v); return new Mat3([x, 0, 0, 0, y, 0, 0, 0, 1]); }
        static fromRotation(angle) { const c = Math.cos(angle * degree), s = Math.sin(angle * degree); return new Mat3([c, s, 0, -s, c, 0, 0, 0, 1]); }
        static fromBasis(right, up) { return new Mat3([right.x, right.y, 0, up.x, up.y, 0, 0, 0, 1]); }
        static fromMat4(value) { return new Mat3(value.m.filter((_, i) => i < 12 && i % 4 !== 3)); }
        static compose(translation, rotation, scale) { return Mat3.fromTranslation(translation).rotate(rotation).scale(scale); }
        translation(v) { if (v instanceof Vec2) { this.m[6] = v.x; this.m[7] = v.y; return this; } return new Vec2(this.m[6], this.m[7]); }
        angle() { return Math.atan2(this.m[0], -this.m[1]) / degree; }
        translate(v) { return this._times(Mat3.fromTranslation(v).m); }
        rotate(angle) { return this._times(Mat3.fromRotation(angle).m); }
        scale(v) { return this._times(Mat3.fromScale(v).m); }
        transformPoint(v) { return this.transformDirection(v).add(new Vec2(this.m[6], this.m[7])); }
        transformDirection(v) { const m = this.m; return new Vec2(m[0] * v.x + m[3] * v.y, m[1] * v.x + m[4] * v.y); }
        decompose() {
            const m = this.m, x = Math.hypot(m[0], m[1]) * (m[0] * m[4] - m[3] * m[1] < 0 ? -1 : 1);
            return {translation: new Vec2(m[6], m[7]), rotation: x === 0 ? 0 : Math.atan2(m[1] / x, m[0] / x) / degree, scale: new Vec2(x, Math.hypot(m[3], m[4]))};
        }
    }
    class Mat4 extends Matrix {
        constructor(given) { super(4, given); }
        static identity() { return new Mat4(); }
        static fromTranslation(v) { return new Mat4([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, v.x, v.y, v.z ?? 0, 1]); }
        static fromScale(v) { const [x, y, z] = both(v); return new Mat4([x, 0, 0, 0, 0, y, 0, 0, 0, 0, z ?? 1, 0, 0, 0, 0, 1]); }
        // Rodrigues' formula.
        static fromRotation(angle, axis) {
            const {x, y, z} = axis.normalize(), c = Math.cos(angle * degree), s = Math.sin(angle * degree), t = 1 - c;
            return new Mat4([t * x * x + c, t * x * y + s * z, t * x * z - s * y, 0, t * x * y - s * z, t * y * y + c, t * y * z + s * x, 0,
                t * x * z + s * y, t * y * z - s * x, t * z * z + c, 0, 0, 0, 0, 1]);
        }
        static fromEuler(x, y, z) {
            const turn = x instanceof Vec3 ? x : {x, y, z};
            return Mat4.fromRotation(turn.z, new Vec3(0, 0, 1)).rotate(turn.y, new Vec3(0, 1, 0)).rotate(turn.x, new Vec3(1, 0, 0));
        }
        static fromBasis(right, up, forward) { return new Mat4([right.x, right.y, right.z, 0, up.x, up.y, up.z, 0, forward.x, forward.y, forward.z, 0, 0, 0, 0, 1]); }
        static lookAt(eye, center, up) {
            const back = eye.subtract(center).normalize(), side = up.cross(back).normalize(), above = back.cross(side);
            const turn = Mat4.fromBasis(side, above, back).transpose();
            return turn.translate(eye.negate());
        }
        static compose(translation, rotation, scale) { return Mat4.fromTranslation(translation).multiply(Mat4.fromEuler(rotation)).scale(scale); }
        translation(v) {
            if (v instanceof Vec3 || v instanceof Vec2) { this.m[12] = v.x; this.m[13] = v.y; this.m[14] = v.z ?? 0; return this; }
            return this._column(3);
        }
        translate(v) { return this._times(Mat4.fromTranslation(v).m); }
        rotate(angle, axis) { return this._times(Mat4.fromRotation(angle, axis).m); }
        scale(v) { return this._times(Mat4.fromScale(v).m); }
        transformPoint(v) { return this.transformDirection(v).add(this._column(3)); }
        transformDirection(v) { const m = this.m; return new Vec3(m[0] * v.x + m[4] * v.y + m[8] * v.z, m[1] * v.x + m[5] * v.y + m[9] * v.z, m[2] * v.x + m[6] * v.y + m[10] * v.z); }
        normalMatrix() { return Mat3.fromMat4(this).inverse().transpose(); }
        extractEuler() {
            const m = this.m, z = Math.atan2(m[1], m[0]), c = Math.cos(z), s = Math.sin(z);
            return new Vec3(Math.atan2(s * m[8] - c * m[9], c * m[5] - s * m[4]), Math.atan2(-m[2], Math.hypot(m[6], m[10])), z).divide(degree);
        }
        decompose() {
            const sides = [0, 1, 2].map(i => this._column(i)), scale = new Vec3(...sides.map(v => v.length()));
            if (Mat3.fromMat4(this).determinant() < 0) scale.x = -scale.x;
            const pure = sides.map((v, i) => { const by = [scale.x, scale.y, scale.z][i]; return by === 0 ? v : v.divide(by); });
            return {translation: this._column(3), rotation: Mat4.fromBasis(...pure).extractEuler(), scale};
        }
    }

    const WEMath = {deg2rad: degree, rad2deg: 1 / degree, smoothStep: ease, mix: (a, b, t) => a + (b - a) * t};
    const WEVector = {angleVector2: angle => turned(new Vec2(1, 0), angle), vectorAngle2: v => Math.atan2(v.y, v.x) / degree};
    const WEColor = {
        normalizeColor: v => new Vec3(v.x / 255, v.y / 255, v.z / 255), expandColor: v => new Vec3(v.x * 255, v.y * 255, v.z * 255),
        // The hue goes once round from 0 to 1.
        rgb2hsv(v) {
            const high = Math.max(v.x, v.y, v.z), spread = high - Math.min(v.x, v.y, v.z);
            let hue = 0;
            if (spread > 0) hue = high === v.x ? (v.y - v.z) / spread + (v.y < v.z ? 6 : 0) : high === v.y ? (v.z - v.x) / spread + 2 : (v.x - v.y) / spread + 4;
            return new Vec3(hue / 6, high === 0 ? 0 : spread / high, high);
        },
        hsv2rgb(v) {
            const turn = Math.floor(v.x * 6), part = v.x * 6 - turn, low = v.z * (1 - v.y), falling = v.z * (1 - part * v.y), rising = v.z * (1 - (1 - part) * v.y);
            const mixes = [[v.z, rising, low], [falling, v.z, low], [low, v.z, rising], [low, falling, v.z], [rising, low, v.z], [v.z, low, falling]];
            // A hue below zero has no place on the wheel.
            return new Vec3(...(mixes[turn % 6] || [undefined, undefined, undefined]));
        }
    };
    return {Vec2, Vec3, Vec4, Mat3, Mat4, WEMath, WEVector, WEColor};
})()
