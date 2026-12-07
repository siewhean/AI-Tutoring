"""Scripted stand ins for the model provider."""


class ScriptedVision:
    model_version = "fake-vision-1"
    cost_cents_per_call = 1.0

    def __init__(self):
        self.script = {}   # label -> (first read, second read)
        self.calls = 0
        self.raw = None    # when set, returned as is (to test malformed provider answers)

    def set(self, **lines):
        self.script = {k: (v if isinstance(v, tuple) else (v, v)) for k, v in lines.items()}

    def read_lines(self, image, labels, **_):
        if self.raw is not None:
            self.calls += 1
            return dict(self.raw)
        n = self.calls % 2
        self.calls += 1
        return {l: self.script[l][n] for l in labels}


PNG = b"\x89PNG\r\n\x1a\n" + b"0" * 64
