export const tunnel: (fd: number, options: string) => boolean;
export const tunState: () => number;
export const complete: (id: number, ok: boolean, mounted: boolean, reason: string) => boolean;
export const host: (options: string, owner: (query: string) => string) => boolean;
export const state: () => number;
export const traffic: (onlyProxy: boolean) => string;
export const network: (netId: number, dns: string) => void;
export const stop: () => void;
