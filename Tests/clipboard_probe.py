"""A named clipboard for hidden Search probes. WebKit's native paste still
reads the system pasteboard and belongs in a separate, explicit check."""
import json
import subprocess
import uuid


class ProbeClipboard:
    def __init__(self):
        self.env = {"SEARCH_CLIPBOARD": "search.probe." + uuid.uuid4().hex}

    def _run(self, script):
        name = json.dumps(self.env["SEARCH_CLIPBOARD"])
        code = ("ObjC.import('AppKit'); "
                f"const b = $.NSPasteboard.pasteboardWithName({name}); " + script)
        return subprocess.run(["osascript", "-l", "JavaScript", "-e", code],
                              capture_output=True, text=True, check=True).stdout

    def copy(self, text):
        self._run("b.clearContents; "
                  f"if (!b.setStringForType({json.dumps(text)}, $.NSPasteboardTypeString)) "
                  "throw Error('Could not set the test clipboard')")

    def paste(self):
        return json.loads(self._run("const value = b.stringForType($.NSPasteboardTypeString); "
                                    "JSON.stringify(value.isNil() ? null : ObjC.unwrap(value))"))

    def close(self):
        self._run("b.releaseGlobally;")
