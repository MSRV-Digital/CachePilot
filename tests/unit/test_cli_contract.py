"""The API drives the CLI by name, so the two must agree."""
import pathlib
import re

from api.utils.executor import CommandExecutor

ROOT = pathlib.Path(__file__).resolve().parents[2]


def cli_commands():
    source = (ROOT / "cli" / "cachepilot").read_text()
    main = source[source.index("main() {"):]
    return set(re.findall(r"^ {8}([a-z][a-z-]*)\)$", main, re.MULTILINE))


def commands_sent_by_api():
    found = set()
    for path in (ROOT / "api" / "services").glob("*.py"):
        found |= set(re.findall(r'executor\.execute\(\s*"([a-z-]+)"', path.read_text()))
    return found


def test_every_allowed_command_exists_in_the_cli():
    assert CommandExecutor.ALLOWED_COMMANDS <= cli_commands()


def test_api_only_sends_allowed_commands():
    sent = commands_sent_by_api()
    assert sent
    assert sent <= CommandExecutor.ALLOWED_COMMANDS


def test_allowed_commands_are_all_used():
    assert CommandExecutor.ALLOWED_COMMANDS == commands_sent_by_api()
