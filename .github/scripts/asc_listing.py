#!/usr/bin/env python3
"""Read or update the App Store text of a version through the App Store Connect API.

    asc_listing.py read  BUNDLE_ID... --version 3.1
        Print, as JSON, each platform's VERSION: its state, every localization's description, keywords,
        promotional text and What's New, and the App Review notes.
    asc_listing.py apply FILE
        FILE lists changes as {"bundle", "platform", "version", "locale", "fields": {name: {"expect", "new"}},
        "reviewNotes": {"expect", "new"}}. A field is changed only when its current text equals "expect",
        so nothing edited since the read is overwritten. Then the version is read back.

Text fields only. Nothing is submitted for review, and no version, build or screenshot is touched.
Uses xcode_cloud.py's token and API client (ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH).
"""
import json, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from xcode_cloud import ASC, fail, errors

FIELDS = ['description', 'keywords', 'promotionalText', 'whatsNew']
EDITABLE = {'PREPARE_FOR_SUBMISSION', 'DEVELOPER_REJECTED', 'REJECTED', 'METADATA_REJECTED', 'INVALID_BINARY'}


def app_id(asc, bundle):
    data = asc.get('/v1/apps', {'filter[bundleId]': bundle, 'fields[apps]': 'bundleId,name'})['data']
    data = [a for a in data if a['attributes']['bundleId'] == bundle]
    if not data: sys.exit('::error::No app with bundle ID %s' % bundle)
    return data[0]['id'], data[0]['attributes']['name']


def versions(asc, aid, version):
    return asc.get_all('/v1/apps/%s/appStoreVersions' % aid,
                       {'filter[versionString]': version, 'fields[appStoreVersions]': 'platform,versionString,appStoreState', 'limit': '50'})


def localizations(asc, vid):
    return asc.get_all('/v1/appStoreVersions/%s/appStoreVersionLocalizations' % vid, {'limit': '50'})


def review_detail(asc, vid):
    code, j = asc.call('GET', '/v1/appStoreVersions/%s/appStoreReviewDetail' % vid)
    return j.get('data') if code == 200 else None


def snapshot(asc, bundle, version):
    aid, name = app_id(asc, bundle)
    out = {'bundle': bundle, 'name': name, 'version': version, 'platforms': []}
    for v in versions(asc, aid, version):
        p = {'platform': v['attributes']['platform'], 'state': v['attributes']['appStoreState'], 'id': v['id'], 'locales': []}
        for loc in localizations(asc, v['id']):
            a = loc['attributes']
            p['locales'].append({'locale': a['locale'], 'id': loc['id'], **{f: a.get(f) for f in FIELDS}})
        rd = review_detail(asc, v['id'])
        p['reviewNotes'] = rd['attributes'].get('notes') if rd else None
        p['reviewDetailId'] = rd['id'] if rd else None
        out['platforms'].append(p)
    return out


def apply(asc, path):
    changes = json.load(open(path))
    report, touched = [], set()
    for c in changes:
        snap = snapshot(asc, c['bundle'], c['version'])
        plat = next((p for p in snap['platforms'] if p['platform'] == c['platform']), None)
        tag = '%s %s %s' % (snap['name'], c['platform'], c['version'])
        if not plat:
            report.append('%s: no such version, skipped' % tag); continue
        if plat['state'] not in EDITABLE:
            report.append('%s: state %s can\'t be edited, skipped' % (tag, plat['state'])); continue
        loc = next((l for l in plat['locales'] if l['locale'] == c['locale']), None)
        if not loc:
            report.append('%s: no %s localization, skipped' % (tag, c['locale'])); continue
        attrs = {}
        for f, want in c.get('fields', {}).items():
            cur = loc.get(f) or ''
            if cur == want['new']: report.append('%s %s: already set' % (tag, f))
            elif cur == want['expect']: attrs[f] = want['new']
            else: report.append('%s %s: text differs from what was read, not changed' % (tag, f))
        if attrs:
            body = {'data': {'type': 'appStoreVersionLocalizations', 'id': loc['id'], 'attributes': attrs}}
            code, j = asc.call('PATCH', '/v1/appStoreVersionLocalizations/' + loc['id'], body=body)
            if code != 200: fail('PATCH %s localization' % tag, code, j)
            report.append('%s: changed %s' % (tag, ', '.join(sorted(attrs))))
        rn = c.get('reviewNotes')
        if rn:
            cur = plat['reviewNotes'] or ''
            if not plat['reviewDetailId']: report.append('%s review notes: no review details yet, skipped' % tag)
            elif cur == rn['new']: report.append('%s review notes: already set' % tag)
            elif cur != rn['expect']: report.append('%s review notes: text differs from what was read, not changed' % tag)
            else:
                body = {'data': {'type': 'appStoreReviewDetails', 'id': plat['reviewDetailId'], 'attributes': {'notes': rn['new']}}}
                code, j = asc.call('PATCH', '/v1/appStoreReviewDetails/' + plat['reviewDetailId'], body=body)
                if code != 200: fail('PATCH %s review notes' % tag, code, j)
                report.append('%s: changed review notes' % tag)
        touched.add((c['bundle'], c['version']))
    print('\n'.join(report))
    print('=== READ BACK ===')
    for b, v in sorted(touched):
        print(json.dumps(snapshot(asc, b, v), ensure_ascii=False, indent=1))


def create(asc, version, pairs):
    """Add VERSION for each BUNDLE:PLATFORM that doesn't have it yet. Nothing else is set or submitted."""
    for pair in pairs:
        bundle, platform = pair.split(':')
        aid, name = app_id(asc, bundle)
        have = [v for v in versions(asc, aid, version) if v['attributes']['platform'] == platform]
        if have:
            print('%s %s %s: already there (%s)' % (name, platform, version, have[0]['attributes']['appStoreState'])); continue
        body = {'data': {'type': 'appStoreVersions', 'attributes': {'platform': platform, 'versionString': version},
                         'relationships': {'app': {'data': {'type': 'apps', 'id': aid}}}}}
        code, j = asc.call('POST', '/v1/appStoreVersions', body=body)
        if code != 201:
            print('%s %s %s: not created (HTTP %s): %s' % (name, platform, version, code, errors(j))); continue
        print('%s %s %s: created (%s)' % (name, platform, version, j['data']['attributes']['appStoreState']))


if __name__ == '__main__':
    asc = ASC()
    if sys.argv[1] == 'read':
        args = sys.argv[2:]
        version = args[args.index('--version') + 1]
        bundles = [a for a in args if a not in ('--version', version)]
        print(json.dumps([snapshot(asc, b, version) for b in bundles], ensure_ascii=False, indent=1))
    elif sys.argv[1] == 'create':
        create(asc, sys.argv[2], sys.argv[3:])
        print('=== AFTER ===')
        bundles = sorted({p.split(':')[0] for p in sys.argv[3:]})
        print(json.dumps([snapshot(asc, b, sys.argv[2]) for b in bundles], ensure_ascii=False, indent=1))
    elif sys.argv[1] == 'apply':
        apply(asc, sys.argv[2])
    else:
        sys.exit(__doc__)
