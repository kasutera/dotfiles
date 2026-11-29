#!/usr/bin/env python3
"""Build the two-line Agents layout from the installed App's shipped defaults."""

import json
import sys
from pathlib import Path
from tempfile import NamedTemporaryFile


# Keep the shipped Agents behavior instead of forking the whole mod.
def replace_once(text, before, after):
    if text.count(before) != 1:
        raise ValueError(f"unsupported shipped mod: expected one occurrence of {before.splitlines()[0]!r}")
    return text.replace(before, after, 1)


def agents_mod(text):
    text = replace_once(
        text,
        "        .px(8)\n        .h(30)\n        .flex_none()\n        .rounded(8)",
        "        .px(8)\n        .h(full && more ? 48 : 30)\n        .flex_none()\n        .rounded(8)",
    )
    title = '''h_flex().flex_1().min_w(0).gap(5).items_center()
          .child(div().min_w(0).max_w(full && more ? 120 : 200).truncate().text_color(idle ? t.muted : t.foreground).child(name))
          .when(full && Boolean(more), el => el.child(div().flex_1().min_w(0).truncate().text_color(t.dim).child(`\u00b7 ${more}`)))'''
    # Some releases spell the middle dot with a JavaScript escape.
    before = f"        .child({title})"
    if before not in text:
        before = before.replace("·", r"\u00b7")
    return replace_once(
        text,
        before,
        "        .child(v_flex().flex_1().min_w(0).gap(3)\n"
        "          .child(div().truncate().text_color(idle ? t.muted : t.foreground).child(name))\n"
        "          .when(full && Boolean(more), el => el.child(div().truncate().text_size(12).text_color(t.dim).child(more))))",
    )


def node_by_id(root, name):
    if root.get("id") == name:
        return root
    for child in root.get("children", []):
        node = node_by_id(child, name)
        if node is not None:
            return node
    return None


def work_layout(text):
    root = json.loads(text)
    agents = node_by_id(root, "agents")
    if not agents or agents.get("content", {}).get("mod") != "agents":
        raise ValueError("unsupported shipped layout: missing agents block")
    agents["content"]["mod"] = "dotfiles-work-agents"
    return json.dumps(root, ensure_ascii=False, indent=2) + "\n"


def write_changed(path, text):
    if path.is_file() and path.read_text(encoding="utf-8") == text:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    with NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent, delete=False) as file:
        file.write(text)
        temporary = Path(file.name)
    temporary.replace(path)


def install(home):
    # Validate every upstream anchor before replacing any existing generated file.
    files = {
        "layouts/dotfiles-work.json": work_layout((home / "layouts/main.json").read_text(encoding="utf-8")),
        "mods/dotfiles-work-agents/main.js": agents_mod((home / "mods/agents/main.js").read_text(encoding="utf-8")),
        "mods/dotfiles-work-agents/mod.json": '{"place":"none"}\n',
    }
    for path, text in files.items():
        write_changed(home / path, text)


if __name__ == "__main__":
    try:
        install(Path(sys.argv[1]))
    except (OSError, ValueError) as error:
        sys.exit(f"Herdr Agents layout: {error}")
