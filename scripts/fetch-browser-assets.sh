#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p wwwroot/js/vendor
download() {
  curl --fail --silent --show-error --location --retry 2 --max-time 55 "$1" -o "wwwroot/js/vendor/$2"
}
npm_cdn=https://cdn.jsdelivr.net/npm
download "$npm_cdn/chart.js@4.5.1/dist/chart.umd.min.js" chart.umd.min.js
download "$npm_cdn/chart.js@4.5.1/LICENSE.md" chart-license.txt
download "$npm_cdn/tesseract.js@6.0.1/dist/tesseract.min.js" tesseract.min.js
download "$npm_cdn/tesseract.js@6.0.1/dist/worker.min.js" worker.min.js
download "$npm_cdn/tesseract.js@6.0.1/LICENSE.md" tesseract-license.txt
download "$npm_cdn/tesseract.js-core@6.1.2/tesseract-core-lstm.wasm.js" tesseract-core-lstm.wasm.js
download "$npm_cdn/tesseract.js-core@6.1.2/LICENSE" tesseract-core-license.txt
download "$npm_cdn/@tesseract.js-data/eng@1.0.0/4.0.0_best_int/eng.traineddata.gz" eng.traineddata.gz
download "https://raw.githubusercontent.com/tesseract-ocr/tessdata_best/main/LICENSE" tessdata-license.txt
