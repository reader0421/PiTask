import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const monacoRoot = process.env.MONACO_EDITOR_DIR;
if (!monacoRoot) {
  throw new Error('MONACO_EDITOR_DIR env var is required');
}

export default {
  root: __dirname,
  base: './',
  resolve: {
    alias: [
      {
        find: /^monaco-editor\/(.+?)(\?.*)?$/,
        replacement: (_, subpath, query = '') => {
          const file = subpath.endsWith('.js') ? subpath : `${subpath}.js`;
          return `${path.join(monacoRoot, 'esm/vs', file)}${query}`;
        },
      },
    ],
  },
  build: {
    outDir: path.resolve(__dirname, '../../Sources/PiTaskDesignSystem/Resources/Monaco'),
    emptyOutDir: true,
    assetsInlineLimit: 0,
    target: 'safari17',
  },
};
