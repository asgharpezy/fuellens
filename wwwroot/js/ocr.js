const editors = new WeakMap();
let worker;
let script;

function size(width, height, limit) {
    const scale = Math.min(1, limit / Math.max(width, height));
    return [Math.max(1, Math.round(width * scale)), Math.max(1, Math.round(height * scale))];
}

function makeCanvas(width, height) {
    const canvas = document.createElement('canvas');
    canvas.width = width;
    canvas.height = height;
    return canvas;
}

function paint(canvas, editor) {
    const context = canvas.getContext('2d');
    context.drawImage(editor.source, 0, 0, canvas.width, canvas.height);
    const rect = editor.crop;
    if (!rect) return;
    const { x, y, w, h } = rect;
    context.fillStyle = 'rgba(0,0,0,.52)';
    context.fillRect(0, 0, canvas.width, y);
    context.fillRect(0, y + h, canvas.width, canvas.height - y - h);
    context.fillRect(0, y, x, h);
    context.fillRect(x + w, y, canvas.width - x - w, h);
    context.strokeStyle = '#c6ef7b';
    context.lineWidth = Math.max(2, canvas.width / 140);
    context.strokeRect(x, y, w, h);
}

function resize(canvas, editor) {
    [canvas.width, canvas.height] = size(editor.source.width, editor.source.height, 900);
    paint(canvas, editor);
}

export async function open(input, canvas) {
    const file = input.files[0];
    if (!file) return false;
    if (!file.type.startsWith('image/') || file.size > 24 * 1024 * 1024)
        throw new Error('Choose a photo under 24 MB in a browser-supported format.');
    const url = URL.createObjectURL(file);
    try {
        const image = new Image();
        image.src = url;
        await image.decode();
        const source = makeCanvas(...size(image.naturalWidth, image.naturalHeight, 2400));
        source.getContext('2d').drawImage(image, 0, 0, source.width, source.height);
        const editor = { source, crop: null, start: null };
        editors.set(canvas, editor);
        resize(canvas, editor);
        const position = event => {
            const bounds = canvas.getBoundingClientRect();
            return { x: Math.max(0, Math.min(canvas.width, (event.clientX - bounds.left) / bounds.width * canvas.width)),
                y: Math.max(0, Math.min(canvas.height, (event.clientY - bounds.top) / bounds.height * canvas.height)) };
        };
        canvas.onpointerdown = event => {
            canvas.setPointerCapture(event.pointerId);
            editor.start = position(event);
        };
        canvas.onpointermove = event => {
            if (!editor.start) return;
            const end = position(event);
            editor.crop = { x: Math.min(end.x, editor.start.x), y: Math.min(end.y, editor.start.y),
                w: Math.abs(end.x - editor.start.x), h: Math.abs(end.y - editor.start.y) };
            paint(canvas, editor);
        };
        canvas.onpointerup = canvas.onpointercancel = () => {
            editor.start = null;
            if (editor.crop && (editor.crop.w < 12 || editor.crop.h < 12)) editor.crop = null;
            paint(canvas, editor);
        };
        return true;
    } catch {
        throw new Error('This image could not be opened. Try a JPEG, PNG or WebP photo.');
    } finally {
        input.value = '';
        URL.revokeObjectURL(url);
    }
}

export function rotate(canvas) {
    const editor = editors.get(canvas);
    const next = makeCanvas(editor.source.height, editor.source.width);
    const context = next.getContext('2d');
    context.translate(next.width, 0);
    context.rotate(Math.PI / 2);
    context.drawImage(editor.source, 0, 0);
    editor.source = next;
    editor.crop = null;
    resize(canvas, editor);
}

export function reset(canvas) {
    const editor = editors.get(canvas);
    editor.crop = null;
    paint(canvas, editor);
}

function render(canvas, limit) {
    const { source, crop } = editors.get(canvas);
    const factor = source.width / canvas.width;
    const area = crop ? [crop.x * factor, crop.y * factor, crop.w * factor, crop.h * factor] : [0, 0, source.width, source.height];
    const dest = makeCanvas(...size(area[2], area[3], limit));
    dest.getContext('2d').drawImage(source, ...area, 0, 0, dest.width, dest.height);
    return dest;
}

export function compress(canvas) {
    return render(canvas, 1200).toDataURL('image/jpeg', .73);
}

async function getWorker() {
    if (!script) {
        script = new Promise((resolve, reject) => {
            const library = document.createElement('script');
            library.src = new URL('js/vendor/tesseract.min.js', document.baseURI).href;
            library.onload = resolve;
            library.onerror = () => { library.remove(); reject(new Error('OCR resources are unavailable.')); };
            document.head.append(library);
        }).catch(error => { script = null; throw error; });
    }
    await script;
    worker ??= Tesseract.createWorker('eng', 1, {
        workerPath: new URL('js/vendor/worker.min.js', document.baseURI).href,
        corePath: new URL('js/vendor/tesseract-core-lstm.wasm.js', document.baseURI).href,
        langPath: new URL('js/vendor', document.baseURI).href,
        workerBlobURL: false
    }).catch(error => { worker = null; throw error; });
    return worker;
}

function preprocess(canvas) {
    const raw = render(canvas, 1700);
    const result = makeCanvas(Math.max(360, raw.width), Math.round(raw.height * Math.max(360, raw.width) / raw.width));
    const context = result.getContext('2d');
    context.drawImage(raw, 0, 0, result.width, result.height);
    const pixels = context.getImageData(0, 0, result.width, result.height);
    const histogram = new Uint32Array(256);
    for (let i = 0; i < pixels.data.length; i += 4) {
        const gray = Math.round(pixels.data[i] * .299 + pixels.data[i + 1] * .587 + pixels.data[i + 2] * .114);
        pixels.data[i] = gray;
        histogram[gray]++;
    }
    const count = result.width * result.height;
    let low = 0;
    let high = 255;
    let dark = histogram[0];
    let light = histogram[255];
    while (low < 254 && dark < count * .03) dark += histogram[++low];
    while (high > low + 1 && light < count * .03) light += histogram[--high];
    for (let i = 0; i < pixels.data.length; i += 4) {
        const gray = (pixels.data[i] - low) * 255 / Math.max(20, high - low) + 8;
        pixels.data[i] = pixels.data[i + 1] = pixels.data[i + 2] = gray;
    }
    context.putImageData(pixels, 0, 0);
    return result;
}

export function candidate(text, previous, next) {
    const lines = text.toUpperCase().split(/\r?\n/);
    const choices = [];
    for (const [index, line] of lines.entries()) {
        const label = /\b(ODO(?:METER)?|TOTAL)\b/.test(line);
        const nearLabel = index > 0 && /\b(ODO(?:METER)?|TOTAL)\s*:?\s*$/.test(lines[index - 1]);
        if (/\b(TRIP|SPEED|RANGE|DISTANCE TO EMPTY|DTE|RPM|KM\s*\/\s*H|MPH|AM|PM|TEMP)\b|\d:\d|%|°/.test(line)) continue;
        for (const match of line.matchAll(/\d{1,3}(?:,\d{2,3})+|\d{1,10}(?:\.\d{1,2})?/g)) {
            const value = Number(match[0].replaceAll(',', ''));
            if (value > 9999999999.99 || previous != null && value < previous || next != null && value > next) continue;
            if (!label && !nearLabel && value < 100 && !(previous != null && previous < 100 && /\bKM\b/.test(line))) continue;
            const distance = previous == null ? 0 : value - previous;
            const score = (label ? 80 : nearLabel ? 65 : 0) + (/\bKM\b/.test(line) ? 10 : 0) +
                (String(Math.trunc(value)).length >= 4 ? 6 : 0) - Math.min(40, distance / 100);
            choices.push({ value, score });
        }
    }
    choices.sort((a, b) => b.score - a.score);
    if (choices[0]?.score === choices[1]?.score && choices[0]?.value !== choices[1]?.value) return null;
    return choices[0]?.value ?? null;
}

let recognition = Promise.resolve();
export function recognize(canvas, previous, next) {
    const task = recognition.then(async () => {
        const instance = await getWorker();
        await instance.setParameters({ tessedit_pageseg_mode: editors.get(canvas).crop ? '7' : '11' });
        const image = preprocess(canvas);
        const { data } = await instance.recognize(image);
        const value = candidate(data.text, previous, next);
        if (value != null) return { value, confidence: data.confidence, text: data.text };
        const { data: fallback } = await instance.recognize(render(canvas, 1700));
        return { value: candidate(fallback.text, previous, next), confidence: fallback.confidence, text: fallback.text };
    });
    recognition = task.catch(() => {});
    return task;
}
