// Aerogel installs launchArgs before the first page script runs.
export interface LaunchFile {
  path: string;
  token: string;
  etag: string;
  size: number;
  write: boolean;
}

export function launchFiles(): LaunchFile[] {
  return (window as Window & {
    aerogel?: { launchArgs?: { files?: LaunchFile[] } };
  }).aerogel?.launchArgs?.files ?? [];
}

export function fileName(file: LaunchFile) {
  return file.path.slice(file.path.lastIndexOf("/") + 1);
}

export function fileUrl(file: LaunchFile) {
  return "/_aerogel/file/" + file.token;
}
