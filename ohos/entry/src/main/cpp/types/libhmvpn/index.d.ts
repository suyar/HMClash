export const start: (fd: number, options: string, owner: (query: string) => string) => boolean;
export const state: () => number;
export const traffic: (onlyProxy: boolean) => string;
export const network: (netId: number, dns: string) => void;
export const stop: () => void;
