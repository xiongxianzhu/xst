import assert from 'node:assert/strict';
import test from 'node:test';
import { detectInstaller, downloadLinks } from '../src/downloads.ts';

function desktop(platform, architecture, bitness = '64') {
  return {
    userAgent: '', maxTouchPoints: 0,
    userAgentData: {
      platform, mobile: false,
      getHighEntropyValues: async () => ({ architecture, bitness }),
    },
  };
}

test('match supported desktop architectures', async () => {
  assert.equal(await detectInstaller(desktop('Windows', 'x86')), 'windows-amd64.exe');
  assert.equal(await detectInstaller(desktop('macOS', 'arm')), 'macos-arm64.dmg');
  assert.equal(await detectInstaller(desktop('macOS', 'x86')), 'macos-amd64.dmg');
  assert.equal(await detectInstaller({userAgent: 'Windows NT 10.0; Win64; x64'}), 'windows-amd64.exe');
});

test('offer manual selection for ambiguous or unsupported devices', async () => {
  for (const client of [
    desktop('Windows', 'arm'), desktop('Windows', 'x86', '32'), desktop('Linux', 'x86'),
    desktop('macOS', ''), {userAgent: 'Macintosh; Intel Mac OS X 10_15_7'},
    {userAgent: 'Macintosh; Intel Mac OS X 10_15_7', maxTouchPoints: 5},
    {userAgent: 'Android; Mobile'},
  ]) assert.equal(await detectInstaller(client), undefined);
});

test('only use a matching release asset with a companion checksum', () => {
  const name = 'xst-1.2.3-macos-arm64.dmg';
  const url = 'https://github.com/xiongxianzhu/xst/releases/download/v1.2.3/' + name;
  const file = {name, browser_download_url: url};
  const checksum = {name: name + '.sha256', browser_download_url: url + '.sha256'};
  const links = (...assets) => downloadLinks({tag_name: 'v1.2.3', assets});
  assert.equal(links(checksum, file).get('macos-arm64.dmg'), url);
  assert.equal(links(file).size, 0);
  assert.equal(links(checksum, {...file, browser_download_url: url.replace('xiongxianzhu', 'other')}).size, 0);
  assert.equal(links(checksum, {...file, browser_download_url: url.replace('v1.2.3', 'v1.2.4')}).size, 0);
});
