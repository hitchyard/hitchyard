import { invite } from './_network.mjs';
export const POST = (request) => invite(request, { ...process.env });
