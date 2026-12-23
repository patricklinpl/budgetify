"""Generate a documented YNAB coverage ledger and static Budgetify route/test map."""
from argparse import ArgumentParser
import json
from pathlib import Path
import re
from subprocess import check_output

import yaml

ROOT = Path(__file__).resolve().parent
METHODS = ('get', 'post', 'put', 'patch', 'delete')


def pattern(path):
    parts = path.split('/')
    return '^' + '/'.join('[^/]+?' if p.startswith('{') else re.escape(p) for p in parts) + '$'


def build(repo):
    spec = yaml.safe_load((ROOT / 'openapi.yaml').read_text())
    pinned = check_output(['git', '-C', str(repo), 'rev-parse', 'HEAD'], text=True).strip()
    routes = {}
    for line, text in enumerate((repo / 'config/routes.rb').read_text().splitlines(), 1):
        match = re.match(r'\s*(get|post|put|patch|delete) "(v1/[^" ]+)", to: "([^"]+)"', text)
        if match:
            verb, path, target = match.groups()
            routes[verb, '/' + re.sub(r':(\w+)', r'{\1}', path)] = {
                'target': target, 'location': f'config/routes.rb:{line}'}
    mentions = {}
    for group in ('contract', 'integration'):
        for file in sorted((repo / 'test' / group).rglob('*_test.rb')):
            for line, text in enumerate(file.read_text().splitlines(), 1):
                call = re.match(r'\s*(get|post|put|patch|delete) "(/v1/[^" ]*(?:#\{[^}]+\}[^" ]*)*)"', text)
                if call:
                    verb, path = call.groups()
                    path = re.sub(r'#\{[^}]+\}', '{value}', path)
                    mentions.setdefault((verb, path), set()).add(str(file.relative_to(repo)))
    operations = []
    official_keys = set()
    fixture = 'fixtures/get-user/401-no-token.json'
    assert json.loads((ROOT / fixture).read_text())['error']['id'] == '401'
    for path, item in spec['paths'].items():
        url = '/v1' + path
        for method in METHODS:
            if method not in item:
                continue
            official_keys.add((method, url))
            op = item[method]
            pat = re.compile(pattern(url))
            tests = sorted({f for (v, p), fs in mentions.items() if method == v and pat.fullmatch(p) for f in fs})
            responses = {}
            for status, response in sorted(op['responses'].items()):
                responses[str(status)] = {
                    'source': 'public_openapi_documentation',
                    'json_schema': response.get('content', {}).get('application/json', {}).get('schema'),
                    'live_evidence': 'missing',
                    'observed_fixtures': [],
                }
            evidence = []
            if op['operationId'] == 'getUser':
                evidence.append({'status': 401, 'scenario': 'GET /v1/user without an Authorization header',
                    'source': 'observed_public_unauthenticated', 'captured_on': '2026-12-13',
                    'fixture': fixture, 'fidelity': 'Observed JSON body recovered from prior capture output; one file-ending newline.'})
            operations.append({'operation_id': op['operationId'], 'method': method.upper(), 'path': url,
                'deprecated': bool(op.get('deprecated')), 'documented_responses': responses,
                'observed_responses_outside_operation_status_list': evidence,
                'budgetify': {'route': routes.get((method, url)), 'literal_request_test_files': tests}})
    return {'openapi_version': spec['info']['version'], 'budgetify_source_revision': pinned,
        'test_map_method': 'Static exact-verb literal path matches, not executed tests or parity verdicts; dynamic helpers may be missed.',
        'operations': operations,
        'budgetify_v1_routes_outside_pinned_spec': [dict(method=m.upper(), path=p, **info)
            for (m, p), info in sorted(routes.items()) if (m, p) not in official_keys]}


if __name__ == '__main__':
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('budgetify_source', type=Path)
    args = parser.parse_args()
    print(json.dumps(build(args.budgetify_source.resolve()), ensure_ascii=False, indent=2))
