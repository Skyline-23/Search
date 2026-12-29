// Run the same assembled script in the binary, registration and worker
// fixtures. Older revisions supplied on the command line can lack a slot.
const fs = require('node:fs');
const path = require('node:path');
const folder = path.join(__dirname, '../../Sources/Search/Features/Extensions');

function block(text, name) {
  const start = 'static let ' + name + ' = #"""\n';
  const parts = text.split(start);
  if (parts.length !== 2 || !parts[1].includes('\n    """#')) throw new Error('Missing Swift block ' + name);
  return parts[1].split('\n    """#')[0].replace(/^    /gm, '');
}

module.exports = function shim(file = path.join(folder, 'ExtensionShims.swift')) {
  const text = fs.readFileSync(file, 'utf8');
  return block(text, 'script').replace(/\\#\(([^)]+)\)/g, (_, name) => {
    switch (name) {
      case 'storageGuard': return block(text, name);
      case 'ExtensionDevtools.shim':
        return block(fs.readFileSync(path.join(folder, 'ExtensionDevtools.swift'), 'utf8'), 'shim');
      case 'guardMark':
      case 'guardFile':
        return text.match(new RegExp('static let ' + name + ' = "([^"]+)"'))[1];
      default: throw new Error('Unknown Swift interpolation ' + name);
    }
  });
};
