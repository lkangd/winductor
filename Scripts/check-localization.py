#!/usr/bin/env python3
"""Audit exact three-language resource coverage and Foundation interpolation contracts."""
import argparse
import json
from pathlib import Path
import plistlib
import re
import subprocess

LANGUAGES = ('en', 'zh-Hans', 'zh-Hant')
# Capture argument positions and ABI-significant length/type, ignoring display widths.
FORMAT = re.compile(r'%(?:(\d+)\$)?[-+ #0]*(?:\d+)?(?:\.\d+)?(hh|ll|[hlLqztj])?([@diuoxXfFeEgGaAcCsSp%])')
ENTRY = re.compile(r'"((?:\\.|[^"\\])*)"\s*=\s*"((?:\\.|[^"\\])*)"\s*;', re.S)


def signature(value):
    result, automatic = {}, 1
    for match in FORMAT.finditer(value):
        position, length, kind = match.groups()
        if kind == '%':
            continue
        index = int(position) if position else automatic
        if not position:
            automatic += 1
        argument = (length or '') + kind
        if index in result and result[index] != argument:
            raise ValueError(f'argument {index} has inconsistent types')
        result[index] = argument
    return result


def read_table(path):
    if path.suffix == '.stringsdict':
        return plistlib.loads(path.read_bytes())
    text = path.read_text()
    pairs = ENTRY.findall(text)
    if len({key for key, _ in pairs}) != len(pairs):
        raise ValueError('duplicate keys')
    # plutil also validates escapes and OpenStep syntax, including unexpected trailing text.
    result = subprocess.run(['/usr/bin/plutil', '-convert', 'json', '-o', '-', str(path)], capture_output=True, text=True)
    if result.returncode:
        raise ValueError(result.stderr or result.stdout)
    return json.loads(result.stdout)


def contract(value):
    if isinstance(value, str):
        if not value.strip():
            raise ValueError('empty translation')
        return signature(value)
    if not isinstance(value, dict) or 'NSStringLocalizedFormatKey' not in value:
        raise ValueError('invalid plural dictionary')
    result = {'format': signature(value['NSStringLocalizedFormatKey']), 'variables': {}}
    variables = re.findall(r'%#@(\w+)@', value['NSStringLocalizedFormatKey'])
    for name in variables:
        rule = value.get(name, {})
        if rule.get('NSStringFormatSpecTypeKey') != 'NSStringPluralRuleType' or 'other' not in rule:
            raise ValueError(f'invalid plural rule {name}')
        argument_type = rule.get('NSStringFormatValueTypeKey')
        forms = {key: item for key, item in rule.items() if not key.startswith('NSString')}
        for form in forms.values():
            signature_form = signature(form)
            if any(kind != argument_type for kind in signature_form.values()):
                raise ValueError(f'incompatible plural value type {name}')
            if not form.strip():
                raise ValueError(f'empty plural form {name}')
        result['variables'][name] = argument_type
    return result


def audit(root):
    errors, tables, inventories = [], {}, {}
    for language in LANGUAGES:
        inventories[language] = {p.name: p for p in (root / f'{language}.lproj').glob('*.strings*')}
    names = set().union(*(set(paths) for paths in inventories.values()))
    if not names:
        errors.append('no resource tables found')
    for name in sorted(names):
        dictionaries = {}
        for language in LANGUAGES:
            path = inventories[language].get(name)
            if path is None:
                errors.append(f'{language}/{name}: missing table')
                continue
            try:
                dictionaries[language] = read_table(path)
            except (ValueError, plistlib.InvalidFileException) as error:
                errors.append(f'{language}/{name}: {error}')
        english = dictionaries.get('en', {})
        tables[name] = {language: len(values) for language, values in dictionaries.items()}
        for language, values in dictionaries.items():
            if values.keys() != english.keys():
                errors.append(f'{language}/{name}: keys differ; missing={sorted(english.keys()-values.keys())}, extra={sorted(values.keys()-english.keys())}')
            for key, value in values.items():
                try:
                    actual = contract(value)
                    if key in english and actual != contract(english[key]):
                        errors.append(f'{language}/{name}/{key}: arguments differ')
                except ValueError as error:
                    errors.append(f'{language}/{name}/{key}: {error}')
    return {'languages': LANGUAGES, 'tables': tables, 'errors': errors, 'status': 'failed' if errors else 'passed'}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--resources', type=Path, default=Path(__file__).resolve().parents[1] / 'Sources/Localization/Resources')
    result = audit(parser.parse_args().resources)
    print(json.dumps(result, indent=2, ensure_ascii=False))
    return bool(result['errors'])


if __name__ == '__main__':
    raise SystemExit(main())
