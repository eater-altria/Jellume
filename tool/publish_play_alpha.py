#!/usr/bin/env python3
"""Upload a verified AAB to Jellume's Google Play Alpha track."""
import argparse
from contextlib import closing
from http.client import HTTPSConnection
import json
import os
from pathlib import Path


HOST = 'androidpublisher.googleapis.com'
APP = '/androidpublisher/v3/applications/app.altriayu.jellume.play'
TRACK = 'alpha'


def request(token, method, path, payload=None, content_type='application/json'):
    with closing(HTTPSConnection(HOST, timeout=180)) as connection:
        connection.request(method, path, body=payload, headers={
            'Authorization': f'Bearer {token}',
            'Content-Type': content_type,
        })
        response = connection.getresponse()
        data = json.loads(response.read() or b'{}')
        if not 200 <= response.status < 300:
            reason = data.get('error', {}).get('message', response.reason)
            raise ValueError(f'Google Play rejected {method} ({response.status}): {reason}')
        return data


def publish(token, bundle, version_code, notes):
    edit_id = request(token, 'POST', f'{APP}/edits', b'{}')['id']
    edit = f'{APP}/edits/{edit_id}'
    tracks = request(token, 'GET', f'{edit}/tracks')['tracks']
    if not any(track['track'] == TRACK for track in tracks):
        raise ValueError('Existing Alpha track could not be verified')
    used_versions = {
        int(code) for track in tracks for release in track.get('releases', [])
        for code in release.get('versionCodes', [])
    }
    for kind in ('apks', 'bundles'):
        artifacts = request(token, 'GET', f'{edit}/{kind}').get(kind, [])
        used_versions.update(int(artifact['versionCode']) for artifact in artifacts)
    highest_version = max(used_versions, default=0)
    if version_code <= highest_version:
        raise ValueError(f'Build {version_code} must exceed the existing build {highest_version}')

    uploaded = request(token, 'POST', f'/upload{edit}/bundles?uploadType=media',
                       bundle.read_bytes(), 'application/octet-stream')
    if uploaded['versionCode'] != version_code:
        raise ValueError('Uploaded bundle version does not match the verified version')
    release = {'versionCodes': [str(version_code)], 'status': 'completed'}
    if notes:
        release['releaseNotes'] = [{'language': 'zh-CN', 'text': notes}]
    payload = json.dumps({'track': TRACK, 'releases': [release]}).encode()
    request(token, 'PUT', f'{edit}/tracks/{TRACK}', payload)
    request(token, 'POST', f'{edit}:validate')
    request(token, 'POST', f'{edit}:commit?changesInReviewBehavior=ERROR_IF_IN_REVIEW')
    print(f'Google Play accepted version code {version_code} for Alpha.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('bundle', type=Path)
    parser.add_argument('version_code', type=int)
    args = parser.parse_args()
    token = os.environ.get('PLAY_ACCESS_TOKEN')
    if not token:
        parser.error('PLAY_ACCESS_TOKEN is required')
    try:
        publish(token, args.bundle, args.version_code, os.environ.get('PLAY_RELEASE_NOTES', ''))
    except (OSError, ValueError, KeyError) as error:
        parser.exit(1, f'{error}\n')


if __name__ == '__main__':
    main()
