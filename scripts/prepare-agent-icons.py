#!/usr/bin/env python3
"""Generate the offline Hook catalog and SVG resources from a Magpie source tree."""
import argparse
import json
from pathlib import Path
import re
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parent.parent
NUMBER = re.compile(r'[-+]?(?:\d*\.\d+|\d+\.?\d*)(?:[eE][-+]?\d+)?')
ARITY = dict(M=2, L=2, H=1, V=1, C=6, S=4, Q=4, T=2, A=7)


def separated_path(path):
    parts, index, command = [], 0, None
    while index < len(path):
        while index < len(path) and path[index] in ' ,\t\r\n':
            index += 1
        if index == len(path):
            break
        if path[index].isalpha():
            command = path[index]
            parts.append(command)
            index += 1
            if command.upper() == 'Z':
                command = None
                continue
        if command is None or command.upper() not in ARITY:
            raise ValueError('Unsupported SVG path command')
        for argument in range(ARITY[command.upper()]):
            while index < len(path) and path[index] in ' ,\t\r\n':
                index += 1
            if command.upper() == 'A' and argument in (3, 4):
                if index >= len(path) or path[index] not in '01':
                    raise ValueError('Invalid SVG arc flag')
                parts.append(path[index])
                index += 1
            else:
                match = NUMBER.match(path, index)
                if match is None:
                    raise ValueError('Incomplete SVG path')
                parts.append(match.group())
                index = match.end()
    return ' '.join(parts)


# Magpie declares most clients as Go struct literals. Some (e.g. DSH)
# assign the same three fields together. Fail if the layout changes.
LITERAL = re.compile(r'ID:\s*"([^"]+)",\s*Name:\s*"([^"]+)",\s*Icon:\s*"([^"]+)"', re.I)
ASSIGNMENT = re.compile(r'\.ID, \w+\.Name, \w+\.Icon[^=\n]*=\s*"([^"]+)",\s*"([^"]+)",\s*"([^"]+)"')
ICONS = ROOT / 'App/Resources/AgentIcons'


def hook_clients(upstream):
    source = (upstream / 'internal/library/hooks.go').read_text()
    match = re.search(r'(?m)^var hookAgents\s*=\s*\[\]string\s*\{([^}]+)\}', source)
    if not match:
        raise ValueError('Missing Magpie hookAgents declaration')
    ids = json.loads('[' + match[1].strip().rstrip(',') + ']')
    if not ids or len(ids) != len(set(ids)):
        raise ValueError('Empty or duplicate Magpie hookAgents')
    clients = {}
    for path in sorted((upstream / 'internal/agent').glob('*.go')):
        if path.name.endswith('_test.go'):
            continue
        text = path.read_text()
        for key, name, icon in LITERAL.findall(text) + ASSIGNMENT.findall(text):
            if key not in ids:
                continue
            if not re.fullmatch(r'[a-zA-Z0-9_.-]+', icon):
                raise ValueError(f'Unexpected icon name for {key}')
            entry = {'name': name, 'icon': icon}
            if clients.setdefault(key, entry) != entry:
                raise ValueError(f'Ambiguous Magpie declaration for {key}')
    missing = set(ids) - clients.keys()
    if missing:
        raise ValueError(f'Missing Magpie declarations: {sorted(missing)}')
    # Present the desktop destination while keeping the original CLI identity.
    clients['codex']['icon'] = 'openai'
    return {key: clients[key] for key in ids}


def normalized_svg(source):
    root = ET.parse(source).getroot()
    if 'viewBox' not in root.attrib:
        root.set('viewBox', f"0 0 {root.attrib['width']} {root.attrib['height']}")
    _, _, width, height = map(float, root.attrib['viewBox'].split())
    scale = 96 / max(width, height)
    root.set('width', str(round(width * scale)))
    root.set('height', str(round(height * scale)))
    # CoreSVG misreads compact arc flags such as '0 013.046'.
    for element in root.iter():
        if 'd' in element.attrib:
            element.set('d', separated_path(element.attrib['d']))
    return ET.tostring(root, encoding='unicode') + '\n'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('upstream', type=Path, help='Magpie source root')
    parser.add_argument('--version', required=True, help='Magpie release tag')
    args = parser.parse_args()
    clients = hook_clients(args.upstream)
    ET.register_namespace('', 'http://www.w3.org/2000/svg')
    ET.register_namespace('xlink', 'http://www.w3.org/1999/xlink')
    # Other gateway clients can still appear in activity and usage.
    keys = {client['icon'] for client in clients.values()}
    keys.update(['zed', 'commandcode', 'workbuddy-color', 'tinycast'])
    source = args.upstream / 'internal/gui/assets/icons'
    # ZCode is a bitmap upstream. Keep our local vector rendition.
    icons = {key: normalized_svg(source / (key + '.svg')) for key in sorted(keys - {'zcode'})}
    ET.parse(ICONS / 'zcode.svg')
    catalog = {'magpie': args.version, 'clients': clients}
    for key, svg in icons.items():
        (ICONS / (key + '.svg')).write_text(svg)
    (ICONS / 'hooks.json').write_text(json.dumps(catalog, ensure_ascii=False, indent=2) + '\n')
    print(f"{args.version}: {len(clients)} Hook clients, {len(keys)} icons")


if __name__ == '__main__':
    main()
