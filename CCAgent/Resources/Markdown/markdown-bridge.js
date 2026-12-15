// The web app's own parser and settings (js/markdown.js), its tokens as a tree the app draws.
function configure() {
  const md = new markdownit({html: false, linkify: true, breaks: true});
  md.disable('image');
  return md;
}
const engines = {m: configure(), t: configure().disable(['emphasis', 'heading', 'lheading', 'code'])};

// What a browser makes of white space (white-space: normal).
const squeeze = s => s.replace(/[ \t\n\r\f]+/g, ' ');

function inline(tokens) {
  const out = [], links = [];
  let b = 0, i = 0, x = 0;
  for (const t of tokens || []) {
    switch (t.type) {
      case 'strong_open': b++; break;
      case 'strong_close': b--; break;
      case 'em_open': i++; break;
      case 'em_close': i--; break;
      case 's_open': x++; break;
      case 's_close': x--; break;
      case 'link_open': links.push(t.attrGet('href') || ''); break;
      case 'link_close': links.pop(); break;
      case 'softbreak': case 'hardbreak': push({s: '\n'}); break;
      case 'code_inline': {
        // Drawn as a browser draws it; copied as it was written.
        const s = squeeze(t.content).trim();
        push(s === t.content ? {s, c: true} : {s, c: true, o: t.content});
        break;
      }
      default: if (t.content) push({s: squeeze(t.content)});
    }
  }
  function push(r) {
    if (b) r.b = true;
    if (i) r.i = true;
    if (x) r.x = true;
    if (links.length) r.l = links[links.length - 1];
    const last = out[out.length - 1];
    // Spaces at a line's two ends, and next to one another, are not drawn.
    if (!r.c && r.s !== '\n' && (!last || last.s.endsWith('\n') || (!last.c && last.s.endsWith(' ')))) r.s = r.s.replace(/^ +/, '');
    if (r.s === '\n' && last && !last.c) last.s = last.s.replace(/ +$/, '');
    if (!r.s) return;
    if (last && !last.c && !r.c && last.b === r.b && last.i === r.i && last.x === r.x && last.l === r.l) last.s += r.s;
    else out.push(r);
  }
  return out;
}

function parse(text, typed) {
  const root = {k: []}, stack = [root];
  const top = () => stack[stack.length - 1];
  const add = n => { (top().k ||= []).push(n); return n; };
  const open = n => stack.push(add(n));
  for (const t of engines[typed ? 't' : 'm'].parse(text, {})) {
    switch (t.type) {
      case 'heading_open': open({t: 'h', n: Number(t.tag.slice(1))}); break;
      case 'paragraph_open': open({t: 'p'}); break;
      case 'bullet_list_open': open({t: 'ul'}); break;
      case 'ordered_list_open': open({t: 'ol', n: Number(t.attrGet('start') ?? 1)}); break;
      case 'list_item_open': open({t: 'li'}); break;
      case 'blockquote_open': open({t: 'q'}); break;
      case 'table_open': open({t: 'table', k: []}); break;
      case 'tr_open': open({t: 'tr', k: []}); break;
      case 'th_open': case 'td_open': open({t: t.tag, a: (/text-align:(\w+)/.exec(t.attrGet('style') || '') || [])[1] || 'left'}); break;
      case 'thead_open': case 'thead_close': case 'tbody_open': case 'tbody_close': break;
      case 'inline': top().r = inline(t.children); break;
      case 'hr': add({t: 'hr'}); break;
      case 'fence': case 'code_block': add({t: 'code', s: t.content}); break;
      default: if (t.nesting < 0 && stack.length > 1) stack.pop();
    }
  }
  return JSON.stringify(root.k || []);
}

// A file's Markdown as HTML (renderMarkdown): tables in a box that scrolls, a code block with a
// link that copies it in place of the web page's button.
let pages;
function page(text, copyScheme) {
  if (!pages) {
    pages = configure();
    pages.renderer.rules.table_open = () => '<div class="md-scroll"><table>';
    pages.renderer.rules.table_close = () => '</table></div>';
    for (const rule of ['fence', 'code_block']) {
      const render = pages.renderer.rules[rule];
      pages.renderer.rules[rule] = (tokens, idx, options, env, self) => '<div class="md-code">' + render(tokens, idx, options, env, self)
        + '<a class="md-copy" href="' + env.copy + '://code?t=' + encodeURIComponent(tokens[idx].content.replace(/\n$/, '')) + '">doc_on_doc</a></div>';
    }
  }
  return pages.render(String(text), {copy: copyScheme});
}
