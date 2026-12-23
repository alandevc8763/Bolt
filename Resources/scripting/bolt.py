"""Controls the terminal a Bolt script runs in.

    from bolt import *
    wait_for("login:")
    send_line("admin")
"""
import json as _json
import os as _os
import re as _re
import socket as _socket
import threading as _threading
from types import SimpleNamespace as _Namespace

__all__ = ["BoltError", "ask", "ask_password", "expect", "host", "log", "read_until", "screen",
           "send", "send_break", "send_line", "sleep", "wait_for"]


class BoltError(Exception):
    """Timeout, closed connection, stopped script or cancelled prompt."""


host = _Namespace(name=_os.environ.get("BOLT_HOST_NAME", ""), address=_os.environ.get("BOLT_HOST_ADDRESS", ""),
                  user=_os.environ.get("BOLT_HOST_USER", ""))

_lock = _threading.Lock()
_channel = None


def _text(english, chinese):
    return chinese if _os.environ.get("BOLT_LANG", "").startswith("zh") else english


def _call(op, **args):
    global _channel
    with _lock:
        if _channel is None:
            path = _os.environ.get("BOLT_SOCKET")
            if not path:
                raise BoltError(_text("This only works inside a Bolt script", "只能在 Bolt 的腳本裡使用"))
            s = _socket.socket(_socket.AF_UNIX, _socket.SOCK_STREAM)
            s.connect(path)
            _channel = s.makefile("rwb")
        _channel.write(_json.dumps({"op": op, "args": args}).encode() + b"\n")
        _channel.flush()
        line = _channel.readline()
    if not line:
        raise BoltError(_text("The script was stopped", "腳本已停止"))
    reply = _json.loads(line)
    if "error" in reply:
        raise BoltError(reply["error"])
    return reply["value"]


def _pattern(p):
    if isinstance(p, str):
        return {"text": p}
    if isinstance(p, _re.Pattern) and isinstance(p.pattern, str):
        flags = "".join(c for f, c in ((_re.I, "i"), (_re.M, "m"), (_re.S, "s"), (_re.X, "x")) if p.flags & f)
        source = p.pattern.replace("(?P<", "(?<")
        return {"regex": "(?%s)%s" % (flags, source) if flags else source}
    raise TypeError(_text("Pass text or the result of re.compile()", "請傳入文字或 re.compile() 的結果"))


def send(text):
    """Types text without pressing Enter."""
    _call("send", text=None if text is None else str(text))


def send_line(text=""):
    """Types text and presses Enter."""
    _call("send", text=None if text is None else str(text) + "\r")


def send_break():
    _call("sendBreak")


def sleep(seconds):
    _call("sleep", timeout=float(seconds))


def wait_for(pattern, timeout=30):
    """Waits for output. Returns the text, or for a regular expression a list: whole match, then groups."""
    hit = _call("waitOne", patterns=[_pattern(pattern)], timeout=float(timeout))
    return hit["groups"][0] if isinstance(pattern, str) else hit["groups"]


def read_until(pattern, timeout=30):
    """Like wait_for, but returns the output before the match."""
    return _call("waitOne", patterns=[_pattern(pattern)], timeout=float(timeout))["before"]


def expect(patterns, timeout=30):
    """Returns the position of the pattern that appears first, or -1 on timeout."""
    hit = _call("wait", patterns=[_pattern(p) for p in patterns], timeout=float(timeout))
    return hit["index"] if hit else -1


def ask(message, default=""):
    """Returns the answer, or None if cancelled."""
    return _call("ask", text=str(message), initial=str(default))


def ask_password(message):
    """Returns the password, or None if cancelled. It is not stored."""
    return _call("askPassword", text=str(message))


def screen():
    """Returns the text now on screen."""
    return _call("screen")


def log(text):
    """Shows a status line; print() does the same."""
    _call("log", text=str(text))
