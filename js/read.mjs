// Gets the text out of a PDF or photo inside the browser. Nothing is sent anywhere here.
// The libraries are served from /vendor and only loaded when a file is picked.
const vendor = new URL('../vendor/', import.meta.url).href;
const MAX_PAGES = 3;
let ocr;

function recognizer() {
  ocr ??= (async () => {
    await new Promise((ok, fail) => {
      const s = Object.assign(document.createElement('script'), { src: `${vendor}tesseract.min.js`, onload: ok, onerror: fail });
      document.head.append(s);
    });
    return window.Tesseract.createWorker('eng', 1, {
      workerPath: `${vendor}worker.min.js`, corePath: `${vendor}core`, langPath: `${vendor}lang`,
      workerBlobURL: false,
    });
  })().catch((e) => { ocr = null; throw e; });
  return ocr;
}

const read = async (image) => (await (await recognizer()).recognize(image)).data.text;

async function pdfText(file) {
  const pdfjs = await import(`${vendor}pdf.min.mjs`);
  pdfjs.GlobalWorkerOptions.workerSrc = `${vendor}pdf.worker.min.mjs`;
  const task = pdfjs.getDocument({ data: await file.arrayBuffer(), isEvalSupported: false });
  try {
    const pdf = await task.promise;
    const pages = [];
    for (let n = 1; n <= Math.min(pdf.numPages, MAX_PAGES); n++) {
      const page = await pdf.getPage(n);
      // Rebuild lines: text on the same height belongs together, left to right.
      const rows = new Map();
      for (const item of (await page.getTextContent()).items) {
        if (!item.str?.trim()) continue;
        const y = Math.round(item.transform[5] / 4);
        rows.set(y, [...(rows.get(y) ?? []), item]);
      }
      let text = [...rows].sort((a, b) => b[0] - a[0])
        .map(([, r]) => r.sort((a, b) => a.transform[4] - b.transform[4]).map((i) => i.str).join(' ')).join('\n');
      if (text.replace(/\s/g, '').length < 20) { // a scanned page has no text layer
        const viewport = page.getViewport({ scale: 2 });
        const canvas = Object.assign(document.createElement('canvas'), { width: viewport.width, height: viewport.height });
        await page.render({ canvasContext: canvas.getContext('2d'), viewport }).promise;
        text = await read(canvas);
      }
      pages.push(text);
    }
    return pages.join('\n');
  } finally {
    await task.destroy();
  }
}

export async function fileText(file) {
  if (file.size > 10 * 1024 * 1024) throw new Error('Files must be under 10 MB.');
  try {
    if (file.type === 'application/pdf') return await pdfText(file);
    if (['image/png', 'image/jpeg'].includes(file.type)) return await read(file);
  } catch (e) {
    console.error(e);
    throw new Error('The file could not be read. Type the fields instead.');
  }
  throw new Error('Use a PDF, PNG or JPEG.');
}
