export const installers = [
  ['windows-amd64.exe', 'Windows', '10 1809+ · x64'],
  ['macos-arm64.dmg', 'macOS', '15+ · Apple Silicon'],
  ['macos-amd64.dmg', 'macOS', '15+ · Intel'],
] as const;

type Installer = typeof installers[number][0];
type Client = {
  userAgent: string;
  maxTouchPoints: number;
  userAgentData?: {
    platform: string;
    mobile: boolean;
    getHighEntropyValues?: (keys: string[]) => Promise<{
      architecture?: string; bitness?: string; wow64?: boolean;
    }>;
  };
};

export async function detectInstaller(client: Client): Promise<Installer | undefined> {
  const { userAgent: ua, userAgentData: hints } = client;
  if (hints?.mobile || /Android|iPhone|iPad|iPod|Windows Phone/i.test(ua)) return;
  if (/Macintosh/.test(ua) && client.maxTouchPoints > 1) return;
  if (hints?.getHighEntropyValues) {
    if (hints.platform !== 'Windows' && hints.platform !== 'macOS') return;
    try {
      const {architecture, bitness, wow64} =
        await hints.getHighEntropyValues(['architecture', 'bitness', 'wow64']);
      if (hints.platform === 'Windows') {
        if (architecture === 'x86' && (bitness === '64' || wow64)) return 'windows-amd64.exe';
      } else if (bitness === '64') {
        if (architecture === 'arm') return 'macos-arm64.dmg';
        if (architecture === 'x86') return 'macos-amd64.dmg';
      }
    } catch {
      // An explicit hint restriction should lead to the manual picker.
    }
    return;
  }
  // A modern Mac can report "Intel Mac" on both architectures.
  if (/Windows NT 10\.0/i.test(ua) && /Win64; x64|WOW64/i.test(ua) && !/ARM/i.test(ua)) {
    return 'windows-amd64.exe';
  }
}

type Release = {
  tag_name: string;
  assets: { name: string; browser_download_url: string }[];
};

export function downloadLinks({ tag_name: tag, assets }: Release) {
  const links = new Map<Installer, string>();
  if (!/^v\d+\.\d+\.\d+$/.test(tag)) return links;
  const files = new Map(assets.map(asset => [asset.name, asset.browser_download_url]));
  for (const [suffix] of installers) {
    const file = 'xst-' + tag.slice(1) + '-' + suffix;
    const url = files.get(file);
    if (url === 'https://github.com/xiongxianzhu/xst/releases/download/' + tag + '/' + file &&
        files.has(file + '.sha256')) {
      links.set(suffix, url);
    }
  }
  return links;
}
