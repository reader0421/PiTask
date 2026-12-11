import * as monaco from 'monaco-editor/editor';
import EditorWorker from 'monaco-editor/editor/editor.worker?worker&inline';
import 'monaco-editor/editor/browser/coreCommands';
import 'monaco-editor/features/wordOperations/register';
import 'monaco-editor/features/linesOperations/register';
import 'monaco-editor/languages/definitions/php/register';
import 'monaco-editor/languages/definitions/javascript/register';
import 'monaco-editor/languages/definitions/typescript/register';
import 'monaco-editor/languages/definitions/css/register';
import 'monaco-editor/languages/definitions/html/register';
import 'monaco-editor/languages/definitions/sql/register';
import 'monaco-editor/languages/definitions/markdown/register';
import 'monaco-editor/languages/definitions/shell/register';
import 'monaco-editor/languages/definitions/yaml/register';
import 'monaco-editor/languages/definitions/python/register';
import 'monaco-editor/languages/definitions/scss/register';
import 'monaco-editor/languages/definitions/less/register';
import 'monaco-editor/languages/definitions/xml/register';
import 'monaco-editor/languages/definitions/go/register';
import 'monaco-editor/languages/definitions/java/register';
import 'monaco-editor/languages/definitions/kotlin/register';
import 'monaco-editor/languages/definitions/swift/register';
import 'monaco-editor/languages/definitions/rust/register';
import 'monaco-editor/languages/definitions/ruby/register';
import 'monaco-editor/languages/definitions/cpp/register';
import 'monaco-editor/languages/definitions/csharp/register';
import 'monaco-editor/languages/definitions/lua/register';
import 'monaco-editor/languages/definitions/dockerfile/register';
import 'monaco-editor/languages/definitions/ini/register';
import 'monaco-editor/features/find/register';
import 'monaco-editor/features/clipboard/register';
import 'monaco-editor/features/contextmenu/register';
import 'monaco-editor/features/codicon/register';

self.MonacoEnvironment = {
  getWorker: () => new EditorWorker(),
};

const LANGUAGES = {
  php: 'php',
  js: 'javascript',
  mjs: 'javascript',
  cjs: 'javascript',
  jsx: 'javascript',
  json: 'javascript',
  ts: 'typescript',
  tsx: 'typescript',
  vue: 'html',
  html: 'html',
  htm: 'html',
  css: 'css',
  scss: 'scss',
  less: 'less',
  sql: 'sql',
  md: 'markdown',
  markdown: 'markdown',
  sh: 'shell',
  bash: 'shell',
  zsh: 'shell',
  yml: 'yaml',
  yaml: 'yaml',
  py: 'python',
  xml: 'xml',
  svg: 'xml',
  plist: 'xml',
  go: 'go',
  java: 'java',
  kt: 'kotlin',
  kts: 'kotlin',
  swift: 'swift',
  rs: 'rust',
  rb: 'ruby',
  c: 'cpp',
  h: 'cpp',
  cc: 'cpp',
  cpp: 'cpp',
  hpp: 'cpp',
  cs: 'csharp',
  lua: 'lua',
  ini: 'ini',
  toml: 'ini',
  conf: 'ini',
  env: 'ini',
};

function detectLanguage(path) {
  const name = (path || '').split('/').pop() || '';
  if (name === 'Dockerfile' || name.endsWith('.Dockerfile') || name.startsWith('Dockerfile.')) {
    return 'dockerfile';
  }
  const ext = name.includes('.') ? name.split('.').pop().toLowerCase() : '';
  return LANGUAGES[ext] || 'plaintext';
}

function post(message) {
  try {
    window.webkit?.messageHandlers?.pitaskMonaco?.postMessage(message);
  } catch {
    // Ignore when previewed outside WKWebView
  }
}

monaco.editor.defineTheme('workbench-dark', {
  base: 'vs-dark',
  inherit: true,
  rules: [],
  colors: {
    'editor.background': '#14171c',
    'editorGutter.background': '#14171c',
    'diffEditor.insertedTextBackground': '#2ea04328',
    'diffEditor.removedTextBackground': '#f8514928',
  },
});

const root = document.getElementById('root');
let mode = null; // 'file' | 'diff'
let fileEditor = null;
let fileModel = null;
let lineDecorations = null;
let diffEditor = null;
let diffModels = [];
let diffListener = null;

function applyTheme(theme) {
  const isLight = theme === 'light';
  document.documentElement.classList.toggle('light', isLight);
  monaco.editor.setTheme(isLight ? 'vs' : 'workbench-dark');
}

function disposeFileEditor() {
  lineDecorations?.clear();
  lineDecorations = null;
  fileEditor?.dispose();
  fileEditor = null;
  fileModel?.dispose();
  fileModel = null;
}

function disposeDiffEditor() {
  diffListener?.dispose();
  diffListener = null;
  if (diffEditor) {
    diffEditor.setModel(null);
    diffEditor.dispose();
    diffEditor = null;
  }
  diffModels.forEach((m) => m.dispose());
  diffModels = [];
}

function ensureFileEditor(fontSize) {
  if (mode === 'file' && fileEditor) return;
  disposeDiffEditor();
  root.innerHTML = '';
  mode = 'file';
  fileEditor = monaco.editor.create(root, {
    readOnly: true,
    domReadOnly: true,
    automaticLayout: true,
    fontSize: fontSize || 13,
    fontFamily: 'SFMono-Regular, Menlo, Monaco, Consolas, monospace',
    lineDecorationsWidth: '3ch',
    minimap: { enabled: false },
    scrollBeyondLastLine: false,
    renderLineHighlight: 'line',
    wordWrap: 'off',
  });
}

function ensureDiffEditor(fontSize, sideBySide) {
  if (mode === 'diff' && diffEditor) return;
  disposeFileEditor();
  root.innerHTML = '';
  mode = 'diff';
  diffEditor = monaco.editor.createDiffEditor(root, {
    readOnly: true,
    originalEditable: false,
    renderSideBySide: Boolean(sideBySide),
    useInlineViewWhenSpaceIsLimited: false,
    automaticLayout: true,
    fontSize: fontSize || 13,
    fontFamily: 'SFMono-Regular, Menlo, Monaco, Consolas, monospace',
    lineDecorationsWidth: '3ch',
    minimap: { enabled: false },
    scrollBeyondLastLine: false,
    ignoreTrimWhitespace: false,
    renderOverviewRuler: false,
    hideUnchangedRegions: { enabled: true },
    maxComputationTime: 5000,
    domReadOnly: true,
  });
  diffListener = diffEditor.onDidUpdateDiff(() => {
    const count = diffEditor?.getLineChanges()?.length || 0;
    post({ type: 'diffStats', changeCount: count });
  });
}

window.PiTaskMonaco = {
  setFile(payload) {
    const { content = '', path = '', fontSize = 13, line = null, theme = 'dark' } = payload || {};
    applyTheme(theme);
    ensureFileEditor(fontSize);
    fileEditor.updateOptions({ fontSize });

    const prev = fileModel;
    fileModel = monaco.editor.createModel(content, detectLanguage(path));
    fileEditor.setModel(fileModel);
    prev?.dispose();

    lineDecorations?.clear();
    if (line && line > 0) {
      const clamped = Math.min(line, fileModel.getLineCount());
      lineDecorations = fileEditor.createDecorationsCollection([
        {
          range: new monaco.Range(clamped, 1, clamped, 1),
          options: {
            isWholeLine: true,
            className: 'pitask-highlight-line',
            linesDecorationsClassName: 'pitask-highlight-glyph',
          },
        },
      ]);
      fileEditor.revealLineInCenter(clamped);
      fileEditor.setPosition({ lineNumber: clamped, column: 1 });
    } else {
      fileEditor.setScrollTop(0);
      fileEditor.setScrollLeft(0);
    }
  },

  setDiff(payload) {
    const { original = '', modified = '', path = '', sideBySide = true, fontSize = 13, theme = 'dark' } = payload || {};
    applyTheme(theme);
    ensureDiffEditor(fontSize, sideBySide);
    diffEditor.updateOptions({ fontSize, renderSideBySide: Boolean(sideBySide) });

    diffEditor.setModel(null);
    diffModels.forEach((m) => m.dispose());
    const lang = detectLanguage(path);
    diffModels = [
      monaco.editor.createModel(original, lang),
      monaco.editor.createModel(modified, lang),
    ];
    diffEditor.setModel({ original: diffModels[0], modified: diffModels[1] });
  },

  updateOptions(payload) {
    const { fontSize, sideBySide, theme } = payload || {};
    if (theme) applyTheme(theme);
    if (mode === 'file' && fileEditor && fontSize) {
      fileEditor.updateOptions({ fontSize });
    }
    if (mode === 'diff' && diffEditor) {
      const opts = {};
      if (fontSize) opts.fontSize = fontSize;
      if (typeof sideBySide === 'boolean') opts.renderSideBySide = sideBySide;
      diffEditor.updateOptions(opts);
    }
  },

  revealLine(line) {
    if (mode !== 'file' || !fileEditor || !fileModel || !line) return;
    const clamped = Math.min(Math.max(1, line), fileModel.getLineCount());
    lineDecorations?.clear();
    lineDecorations = fileEditor.createDecorationsCollection([
      {
        range: new monaco.Range(clamped, 1, clamped, 1),
        options: {
          isWholeLine: true,
          className: 'pitask-highlight-line',
          linesDecorationsClassName: 'pitask-highlight-glyph',
        },
      },
    ]);
    fileEditor.revealLineInCenter(clamped);
    fileEditor.setPosition({ lineNumber: clamped, column: 1 });
  },

  goToDiff(direction) {
    if (mode === 'diff' && diffEditor) {
      diffEditor.goToDiff(direction === 'previous' ? 'previous' : 'next');
    }
  },
};

post({ type: 'ready' });
