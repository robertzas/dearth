#!/usr/bin/env python3
"""What a new session needs, in one call (AGENTS.md, Session protocol).

    tool/start.py              state, latest CI run, next package with its items
    tool/start.py --item ID    one roadmap item or package (PERF-4, START-1)
    tool/start.py --check      docs are short and name real paths, env vars,
                              tool flags and toolchain versions
    tool/start.py --self-test  regression cases for the docs checks
"""
import os
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
MAX_AGENTS_BYTES = 13_000  # about 5,000 tokens, carried by every request
MAX_PROGRESS_LINES = 40
PACKAGE = re.compile(r"^\d+\. \*\*([A-Z]+-\w+)\*\* (.*?): (.*)$", re.M)

# Project docs/CI/config trusted to describe real paths and flags, including
# files docs-only pushes skip building (they still run --check in docs.yml).
CHECKED_DOCS = ("AGENTS.md", "PROGRESS.md", "ROADMAP.md", "SPEC.md", "README.md", "compose.yml", ".env.example")
CHECKED_GLOBS = ("docs/*.md", "skills/**/*.md", ".github/**/*.yml", ".github/**/*.yaml")

# Conservative path detection: only repo-rooted prefixes, paths with a known
# source/doc extension, or directory tokens ending in '/'. This avoids API
# routes like `screen/off`, image names like `nickfedor/watchtower`, external
# paths (`../dearth_webapp`, `/data`), wildcards/placeholders and expressions.
PATH_EXTENSIONS = {
    ".dart", ".sh", ".py", ".md", ".yml", ".yaml", ".json", ".txt", ".js", ".mjs", ".ts",
    ".png", ".svg", ".xml", ".kts", ".gradle", ".toml", ".lock", ".wasm", ".mp3", ".ttf",
    ".flac", ".webp", ".html", ".css", ".example", ".tmpl", ".sha256", ".properties",
}
PATH_PREFIXES = ("docs/", "tool/", "skills/", "packages/", "apps/", "hub/", "e2e/", ".github/")
# Tokens that intentionally name things not present in the checkout, with why.
INTENTIONAL_MISSING = {
    "THOUGHTS.md": "owner's gitignored inbox (AGENTS.md → Session protocol)",
    "SUGGESTIONS.md": "replaced by ROADMAP.md; historical mention",
    "key.properties": "local gitignored Android signing config (docs/development.md)",
    "sw.js": "generated into the web build by tool/build_web.sh",
    "apps/dearth_app/test/zz_shots_test.dart": "temporary render test the Toybox skill says to delete before committing",
}

# DEARTH_* variables that are deliberately not HubConfig settings.
NON_HUB_ENV = {
    "DEARTH_IMAGE": "compose image override",
    "DEARTH_HTTP_PORT": "compose host port (the Hub's own setting is DEARTH_PORT)",
    "DEARTH_PHOTO_FOLDER": "compose host folder mount",
    "DEARTH_MUSIC_FOLDER": "compose host folder mount",
    "DEARTH_VERSION": "app --dart-define and Hub image version (server/connections.dart)",
    "DEARTH_E2E": "app --dart-define for E2E semantics",
    "DEARTH_E2E_PHOTOS": "E2E fixture photo folder",
    "DEARTH_TOOL": "logcat protocol prefix between app and frame scripts",
    "DEARTH_HUB_BIN": "tool/e2e.sh and tool/web_perf.sh compiled-Hub override",
    "DEARTH_ALLOW_DEBUG_SIGNING": "Android Gradle debug-signing override",
    "DEARTH_KEYSTORE_PATH": "Android Gradle release signing",
    "DEARTH_KEYSTORE_PASSWORD": "Android Gradle release signing",
    "DEARTH_KEY_ALIAS": "Android Gradle release signing",
    "DEARTH_KEY_PASSWORD": "Android Gradle release signing",
    "DEARTH_RELEASE_SIGNED": "CI release-build marker",
    "DEARTH_VOICE_BATCH": "tool/sounds voice synthesis batch size",
}


def text(name: str) -> str:
    return (ROOT / name).read_text(encoding="utf-8")


def run(*cmd: str) -> str:
    try:
        done = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, timeout=20)
    except (OSError, subprocess.TimeoutExpired) as e:
        return f"({cmd[0]} didn't answer: {type(e).__name__})"
    return (done.stdout or done.stderr).strip()


def item(roadmap: str, wanted: str) -> str:
    """The section or the feature bullet of one id."""
    found = re.search(rf"^### {re.escape(wanted)} .*?(?=^#|^---)", roadmap, re.M | re.S) or re.search(
        rf"^- \*\*{re.escape(wanted)}\b.*?(?=^- |^#|^---|^$)", roadmap, re.M | re.S)
    return found[0].strip() if found else f"{wanted}: not in ROADMAP.md"


def show(roadmap: str, wanted: str) -> None:
    for name, title, ids in PACKAGE.findall(roadmap):
        if name == wanted:
            print(f"## {name}: {title}\n")
            for each in ids.split(", "):
                print(item(roadmap, each) + "\n")
            return
    print(item(roadmap, wanted))


def checked_docs() -> list[str]:
    docs = list(CHECKED_DOCS)
    for pattern in CHECKED_GLOBS:
        docs += [p.relative_to(ROOT).as_posix() for p in sorted(ROOT.glob(pattern)) if p.is_file()]
    return docs


def _index_paths(paths: list[str]) -> set[str]:
    """Every path plus each of its segment suffixes, so relative references
    like `integration_test/perf_test.dart` or `workflows/build.yml` resolve."""
    indexed: set[str] = set()
    for raw in paths:
        path = raw.strip("/")
        if not path:
            continue
        parts = path.split("/")
        for i in range(len(parts)):
            indexed.add("/".join(parts[i:]))
    return indexed


def repo_paths() -> set[str]:
    skip = {".git", ".dart_tool", "build", "node_modules", "dist", "coverage", ".cache", ".work"}
    found: list[str] = []
    for dirpath, dirnames, filenames in os.walk(ROOT):
        rel = pathlib.Path(dirpath).relative_to(ROOT).as_posix()
        rel = "" if rel == "." else rel
        dirnames[:] = [d for d in dirnames if d not in skip]
        for d in dirnames:
            found.append(f"{rel}/{d}" if rel else d)
        for f in filenames:
            found.append(f"{rel}/{f}" if rel else f)
    return _index_paths(found)


def _path_candidates(token: str) -> list[str]:
    if "://" in token:
        return []
    parts = re.split(r"\s+", token.strip()) if re.search(r"\s", token) else [token.strip()]
    out: list[str] = []
    for raw in parts:
        if "://" in raw or "=" in raw:
            continue
        word = raw.strip("'\"`(),;[]{}")
        if not word or not re.fullmatch(r"[A-Za-z0-9_.\-/+]+", word):
            continue
        if word.startswith(("/", "~", "../", "./", "package:", "-")):
            continue
        base = word.rstrip("/")
        has_ext = any(base.endswith(ext) for ext in PATH_EXTENSIONS)
        if "/" in word:
            if word.startswith(PATH_PREFIXES) or word.endswith("/") or has_ext:
                out.append(word)
        elif has_ext or word in ("Dockerfile", "LICENSE"):
            out.append(word)
    return out


def path_problems(doc: str, content: str, paths: set[str]) -> list[str]:
    problems: list[str] = []
    seen: set[str] = set()
    for match in re.finditer(r"`([^`\n]+)`", content):
        for candidate in _path_candidates(match.group(1)):
            target = candidate.rstrip("/")
            if target in INTENTIONAL_MISSING or target in paths:
                continue
            if (doc, candidate) in seen:
                continue
            seen.add((doc, candidate))
            line = content.count("\n", 0, match.start()) + 1
            problems.append(f"{doc}:{line}: names {candidate}, which doesn't exist")
    return problems


def hub_env_names(config_source: str) -> set[str]:
    return set(re.findall(r"\bDEARTH_[A-Z0-9_]+\b", config_source))


def doc_env_problems(doc: str, content: str, known: set[str]) -> list[str]:
    problems: list[str] = []
    seen: set[tuple[int, str]] = set()
    for match in re.finditer(r"\bDEARTH_[A-Z0-9_]+\b", content):
        name = match.group(0)
        if name in known:
            continue
        line = content.count("\n", 0, match.start()) + 1
        if (line, name) in seen:
            continue
        seen.add((line, name))
        problems.append(f"{doc}:{line}: {name} is not a HubConfig setting or a known non-Hub variable")
    return problems


def spec_env_table_problems(spec: str, hub_envs: set[str]) -> list[str]:
    section = re.search(r"^### 14\.5 Configuration \(environment\)\n(.*?)(?=^### |\Z)", spec, re.M | re.S)
    if not section:
        return ["SPEC.md: §14.5 Configuration (environment) section is missing"]
    names: set[str] = set()
    for line in section.group(1).splitlines():
        if not line.startswith("|"):
            continue
        cell = line.split("|")[1]
        last = None
        for token in re.findall(r"`([^`]+)`", cell):
            if re.fullmatch(r"DEARTH_[A-Z0-9_]+", token):
                names.add(token)
                last = token
            elif token == "_FILE" and last:
                names.add(last + "_FILE")
    if not names:
        return ["SPEC.md §14.5: no DEARTH_* variables found in the configuration table"]
    return [
        f"SPEC.md §14.5 documents {name}, which HubConfig does not read"
        for name in sorted(names) if name not in hub_envs
    ]


def _action_default(action: str, name: str) -> str | None:
    found = re.search(rf"^  {re.escape(name)}:\s*$", action, re.M)
    if not found:
        return None
    rest = action[found.end():]
    end = re.search(r"^  \S", rest, re.M)
    if end:
        rest = rest[:end.start()]
    default = re.search(r"^\s+default:\s*(\S+)\s*$", rest, re.M)
    return default.group(1).strip("'\"") if default else None


def parse_toolchain(build: str, setup: str, docker: str, settings: str, wrapper: str) -> tuple[dict[str, str], list[str]]:
    """Read the pinned toolchain from CI, the setup action, Dockerfile and the
    Android Gradle files; report source mismatches or missing pins."""
    problems: list[str] = []
    pins: dict[str, str] = {}

    def take(key: str, pattern: str, source: str, label: str, flags: int = re.M) -> None:
        found = re.search(pattern, source, flags)
        if not found:
            problems.append(f"toolchain: could not find {label}")
            return
        pins[key] = found.group(1)

    take("flutter", r"^\s*FLUTTER_VERSION:\s*([0-9][^\s#]*)", build, "FLUTTER_VERSION in .github/workflows/build.yml")
    take("dart", r"^\s*DART_VERSION:\s*([0-9][^\s#]*)", build, "DART_VERSION in .github/workflows/build.yml")
    flutter_setup = _action_default(setup, "flutter-version")
    dart_setup = _action_default(setup, "dart-version")
    if not flutter_setup:
        problems.append("toolchain: could not find flutter-version default in .github/actions/setup/action.yml")
    elif pins.get("flutter") and flutter_setup != pins["flutter"]:
        problems.append(f"toolchain: setup action Flutter {flutter_setup} != build.yml {pins['flutter']}")
    if not dart_setup:
        problems.append("toolchain: could not find dart-version default in .github/actions/setup/action.yml")
    elif pins.get("dart") and dart_setup != pins["dart"]:
        problems.append(f"toolchain: setup action Dart {dart_setup} != build.yml {pins['dart']}")
    take("docker_dart", r"^ARG\s+DART_VERSION=([0-9][^\s#]*)", docker, "DART_VERSION in Dockerfile")
    if pins.get("docker_dart") and pins.get("dart") and pins["docker_dart"] != pins["dart"]:
        problems.append(f"toolchain: Dockerfile Dart {pins['docker_dart']} != build.yml {pins['dart']}")
    nodes = set(re.findall(r"^\s*node-version:\s*['\"]?([0-9][^\s'\"#]*)", build, re.M))
    if not nodes:
        problems.append("toolchain: could not find node-version in .github/workflows/build.yml")
    elif len(nodes) > 1:
        problems.append(f"toolchain: build.yml has conflicting node-version pins {sorted(nodes)}")
    else:
        pins["node"] = next(iter(nodes))
    take("agp", r'id\("com\.android\.application"\)\s+version\s+"([^"]+)"', settings, "AGP version in settings.gradle.kts")
    take("kotlin", r'id\("org\.jetbrains\.kotlin\.android"\)\s+version\s+"([^"]+)"', settings, "Kotlin version in settings.gradle.kts")
    take("gradle", r"gradle-([0-9][0-9A-Za-z.\-]*)-all\.zip", wrapper, "Gradle version in gradle-wrapper.properties")
    return pins, problems


def _compatible(mention: str, pin: str) -> bool:
    return pin == mention or pin.startswith(mention + ".")


def doc_toolchain_problems(docs: dict[str, str], pins: dict[str, str]) -> list[str]:
    problems: list[str] = []

    def paragraph(content: str, marker: str) -> str | None:
        lines = content.splitlines()
        for i, line in enumerate(lines):
            if marker in line:
                block = [line]
                for extra in lines[i + 1:]:
                    if not extra.strip():
                        break
                    block.append(extra)
                return "\n".join(block)
        return None

    checks = (
        ("README.md", "You need"),
        ("docs/development.md", "**Toolchain**"),
    )
    patterns = (
        ("Flutter", r"\bFlutter\s+(\d+(?:\.\d+)+)", "flutter"),
        ("Dart", r"\bDart\s+(\d+(?:\.\d+)+)", "dart"),
        ("Node", r"\bNode(?:\.js)?\s+(\d+(?:\.\d+)*)", "node"),
        ("AGP", r"\bAGP\s+(\d+(?:\.\d+)+)", "agp"),
        ("Kotlin", r"\bKotlin\s+(\d+(?:\.\d+)+)", "kotlin"),
        ("Gradle", r"\bGradle\s+(\d+(?:\.\d+)+)", "gradle"),
    )
    for doc, marker in checks:
        block = paragraph(docs.get(doc, ""), marker)
        if block is None:
            problems.append(f"{doc}: toolchain paragraph ({marker}) not found")
            continue
        for label, pattern, key in patterns:
            pin = pins.get(key)
            if not pin:
                continue
            for mention in re.findall(pattern, block):
                if not _compatible(mention, pin):
                    problems.append(f"{doc}: mentions {label} {mention}, but the pinned toolchain is {pin}")
    spec = docs.get("SPEC.md", "")
    client = next((line for line in spec.splitlines() if line.startswith("| Client |")), None)
    if client:
        for mention in re.findall(r"\bFlutter\s+(\d+\.\d+)\.x", client):
            pin = pins.get("flutter")
            if pin and not _compatible(mention, pin):
                problems.append(f"SPEC.md §7.4: mentions Flutter {mention}.x, but pinned Flutter is {pin}")
        for mention in re.findall(r"\bDart\s+(\d+(?:\.\d+)*)", client):
            pin = pins.get("dart")
            if pin and not _compatible(mention, pin):
                problems.append(f"SPEC.md §7.4: mentions Dart {mention}, but pinned Dart is {pin}")
    return problems


def script_usage_flags(scripts: list[pathlib.Path]) -> dict[str, set[str]]:
    """Flags a tool script documents or accepts in its usage header/docstring.
    Only the leading comment block/module docstring is used so flags belonging
    to invoked external commands (adb, grep, flutter) aren't mistaken for the
    tool's own options."""
    result: dict[str, set[str]] = {}
    for path in scripts:
        source = path.read_text(encoding="utf-8")
        if path.suffix == ".sh":
            header: list[str] = []
            started = False
            for line in source.splitlines()[:120]:
                if line.startswith("#!"):
                    continue
                if line.startswith("#"):
                    header.append(line)
                    started = True
                elif started:
                    break
            region = "\n".join(header)
        elif path.suffix == ".py":
            found = re.match(
                r'(?:\ufeff)?(?:\s*#![^\n]*\n)?(?:\s*#[^\n]*\n)*\s*(?:"""(.*?)"""|\'\'\'(.*?)\'\'\')',
                source, re.S,
            )
            region = (found.group(1) or found.group(2)) if found else ""
        else:
            continue
        flags = set(re.findall(r"--[A-Za-z][A-Za-z0-9_-]*", region))
        if "--help" in source:
            flags.add("--help")
        result[path.relative_to(ROOT).as_posix()] = flags
    return result


def flag_problems(docs: dict[str, str], usage: dict[str, set[str]]) -> list[str]:
    by_base: dict[str, list[str]] = {}
    for rel in usage:
        by_base.setdefault(pathlib.Path(rel).name, []).append(rel)

    def scripts_in(token: str) -> set[str]:
        found = {rel for rel in usage if rel in token}
        for name, rels in by_base.items():
            if re.search(rf"(?<![\w./-]){re.escape(name)}(?![\w./-])", token):
                found.update(rels)
        return found

    problems: list[str] = []
    for doc, content in docs.items():
        for line_no, line in enumerate(content.splitlines(), 1):
            tokens = re.findall(r"`([^`\n]+)`", line)
            token_scripts = {token: scripts_in(token) for token in tokens}
            line_scripts: set[str] = set().union(*token_scripts.values()) if token_scripts else set()
            if not line_scripts:
                continue
            for token in tokens:
                flags = re.findall(r"(?<![\w-])--[A-Za-z][A-Za-z0-9-]*", token)
                if not flags:
                    continue
                targets = token_scripts[token] or line_scripts
                allowed: set[str] = set().union(*(usage.get(rel, set()) for rel in targets))
                for flag in flags:
                    if flag not in allowed:
                        where = ", ".join(sorted(targets))
                        problems.append(f"{doc}:{line_no}: {flag} is not a flag of {where}")
    return problems


def check() -> int:
    problems: list[str] = []
    size = len(text("AGENTS.md").encode())
    if size > MAX_AGENTS_BYTES:
        problems.append(f"AGENTS.md is {size:,} bytes (limit {MAX_AGENTS_BYTES:,}): move detail to docs/development.md")
    lines = len(text("PROGRESS.md").splitlines())
    if lines > MAX_PROGRESS_LINES:
        problems.append(f"PROGRESS.md is {lines} lines (limit {MAX_PROGRESS_LINES}): drop old sessions")

    docs = {name: text(name) for name in checked_docs()}
    paths = repo_paths()
    config_source = text("hub/dearth_hub/lib/src/config.dart")
    hub_envs = hub_env_names(config_source)
    known_env = hub_envs | set(NON_HUB_ENV)
    for doc, content in docs.items():
        problems += path_problems(doc, content, paths)
        problems += doc_env_problems(doc, content, known_env)
    problems += spec_env_table_problems(docs["SPEC.md"], known_env)

    scripts = sorted(
        list(ROOT.glob("tool/**/*.sh")) + list(ROOT.glob("tool/**/*.py")) + list(ROOT.glob("skills/**/scripts/*.py"))
    )
    problems += flag_problems(docs, script_usage_flags(scripts))

    pins, pin_problems = parse_toolchain(
        text(".github/workflows/build.yml"),
        text(".github/actions/setup/action.yml"),
        text("Dockerfile"),
        text("apps/dearth_app/android/settings.gradle.kts"),
        text("apps/dearth_app/android/gradle/wrapper/gradle-wrapper.properties"),
    )
    problems += pin_problems
    problems += doc_toolchain_problems(docs, pins)

    roadmap = text("ROADMAP.md")
    for name, _, ids in PACKAGE.findall(roadmap):
        problems += [f"ROADMAP.md: {name} lists {i}, which has no section" for i in ids.split(", ") if "not in ROADMAP" in item(roadmap, i)]
    print("\n".join(problems) or "context docs: ok")
    return 1 if problems else 0


def self_test() -> int:
    failures: list[str] = []

    def expect(name: str, got, want_fail: bool) -> None:
        failed = bool(got)
        if failed != want_fail:
            failures.append(f"{name}: expected {'failure' if want_fail else 'clean'}, got {got}")

    paths = _index_paths([
        "tool/foo.sh",
        ".github/workflows/build.yml",
        "apps/dearth_app/integration_test/perf_test.dart",
        "apps/dearth_app/test/support",
        "apps/dearth_app/test/support/app_harness.dart",
        "packages/dearth_core/lib/src/toybox/games.dart",
        "tool/icons/make_icons.sh",
    ])
    expect("absolute path ignored", path_problems("x.md", "`/tmp/foo.sh`", paths), False)
    expect("url ignored", path_problems("x.md", "`https://example.com/a.md`", paths), False)
    expect("wildcard ignored", path_problems("x.md", "`tool/perf/baseline-<model>.json`", paths), False)
    expect("api route ignored", path_problems("x.md", "`screen/off`", paths), False)
    expect("parent path ignored", path_problems("x.md", "`../dearth_webapp`", paths), False)
    expect("expression ignored", path_problems("x.md", "`op.h`", paths), False)
    expect("intentional missing allowed", path_problems("x.md", "`THOUGHTS.md`", paths), False)
    expect("rooted path exists", path_problems("x.md", "`tool/foo.sh`", paths), False)
    expect("relative suffix exists", path_problems("x.md", "`workflows/build.yml`", paths), False)
    expect("relative file path exists", path_problems("x.md", "`integration_test/perf_test.dart`", paths), False)
    expect("relative dir path exists", path_problems("x.md", "`test/support/`", paths), False)
    expect("command path exists", path_problems("x.md", "`python3 tool/foo.sh --check`", paths), False)
    expect("missing rooted path", path_problems("x.md", "`docs/missing.md`", paths), True)
    expect("missing relative path", path_problems("x.md", "`integration_test/missing_test.dart`", paths), True)
    expect("missing command path", path_problems("x.md", "`python3 tool/missing.py`", paths), True)

    hub = {"DEARTH_PORT", "DEARTH_SECRET_KEY", "DEARTH_SECRET_KEY_FILE"}
    known = hub | set(NON_HUB_ENV)
    expect("known hub env", doc_env_problems("x.md", "`DEARTH_PORT`", known), False)
    expect("allowlisted non-hub env", doc_env_problems("x.md", "`DEARTH_HUB_BIN`", known), False)
    expect("unknown env", doc_env_problems("x.md", "`DEARTH_PORTT`", known), True)
    table = "### 14.5 Configuration (environment)\n\n| Variable | Default | Purpose |\n|---|---|---|\n| `DEARTH_PORT` | `8080` | port |\n| `DEARTH_SECRET_KEY` / `_FILE` | — | key |\n\n### 14.6 Deployment\n"
    expect("spec env table known", spec_env_table_problems(table, hub), False)
    expect("spec env table typo", spec_env_table_problems(table.replace("DEARTH_PORT", "DEARTH_PORTT"), hub), True)
    expect("spec env table _FILE missing", spec_env_table_problems(table, {"DEARTH_PORT", "DEARTH_SECRET_KEY"}), True)

    build = "env:\n  FLUTTER_VERSION: 3.50.3\n  DART_VERSION: 3.14.3\njobs:\n  a:\n    steps:\n      - with:\n          node-version: 26\n  b:\n    steps:\n      - with:\n          node-version: 26\n"
    setup = "inputs:\n  flutter-version:\n    description: x\n    default: 3.50.3\n  dart-version:\n    description: y\n    default: 3.14.3\n"
    docker = "ARG DART_VERSION=3.14.3\n"
    settings = 'plugins {\n  id("com.android.application") version "9.4.1" apply false\n  id("org.jetbrains.kotlin.android") version "2.4.20" apply false\n}\n'
    wrapper = "distributionUrl=https\\://services.gradle.org/distributions/gradle-9.6.1-all.zip\n"
    pins, pin_problems = parse_toolchain(build, setup, docker, settings, wrapper)
    expect("toolchain pins agree", pin_problems, False)
    expect("setup flutter drift", parse_toolchain(build, setup.replace("3.50.3", "3.50.4"), docker, settings, wrapper)[1], True)
    expect("docker dart drift", parse_toolchain(build, setup, docker.replace("3.14.3", "3.14.2"), settings, wrapper)[1], True)
    docs = {
        "README.md": "You need **Flutter 3.50.3** (Dart 3.14), and Node.js 26 LTS.\n",
        "docs/development.md": "**Toolchain**: Flutter 3.50.3 and Dart 3.14.3; AGP 9.4.1, Kotlin 2.4.20 and Gradle 9.6.1, Flutter 3.50 knows. Node 26.\n",
        "SPEC.md": "| Client | **Flutter 3.50.x (stable), Dart 3.14** | x |\n",
    }
    expect("toolchain docs agree", doc_toolchain_problems(docs, pins), False)
    stale = dict(docs, **{"README.md": docs["README.md"].replace("3.50.3", "3.50.2")})
    expect("toolchain doc drift", doc_toolchain_problems(stale, pins), True)
    expect("toolchain doc dart drift", doc_toolchain_problems(dict(docs, **{"docs/development.md": docs["docs/development.md"].replace("3.14.3", "3.14.2")}), pins), True)

    usage = {"tool/foo.sh": {"--check"}}
    expect("inline flag exists", flag_problems({"x.md": "`tool/foo.sh --check`"}, usage), False)
    expect("inline flag missing", flag_problems({"x.md": "`tool/foo.sh --bogus`"}, usage), True)
    expect("line flag missing", flag_problems({"x.md": "`tool/foo.sh` (`--bogus`)"}, usage), True)
    expect("external command flag ignored", flag_problems({"x.md": "`dumpsys SurfaceFlinger --latency`"}, usage), False)

    if failures:
        print("\n".join(failures), file=sys.stderr)
        return 1
    print("start.py self-test: ok")
    return 0


def main() -> int:
    args = sys.argv[1:]
    if args == ["--check"]:
        return check()
    if args == ["--self-test"]:
        return self_test()
    roadmap = text("ROADMAP.md")
    if len(args) == 2 and args[0] == "--item":
        show(roadmap, args[1])
        return 0
    if args:
        print(__doc__)
        return 0 if args[0] in ("-h", "--help") else 2
    print(text("PROGRESS.md").split("## In progress", 1)[1].join(["## In progress", ""]).strip())
    print("\n## Repo\n")
    print(run("git", "status", "--short", "--branch"))
    print("CI:", run("gh", "run", "list", "--workflow", "build.yml", "--branch", "main", "-L", "1",
                     "--json", "status,conclusion,displayTitle,databaseId",
                     "-q", r'.[] | "\(.status) \(.conclusion) \(.databaseId) \(.displayTitle)"'))
    inbox = ROOT / "THOUGHTS.md"
    if inbox.exists() and inbox.read_text(encoding="utf-8").strip():
        print("THOUGHTS.md has new lines from the owner: sort them first")
    first = PACKAGE.search(roadmap)
    print("\n# Next up\n")
    if first:
        show(roadmap, first[1])
    else:
        print("No package is queued: ask the owner.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
