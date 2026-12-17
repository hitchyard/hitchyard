import { apply } from './_network.mjs';
export const POST = (request) => apply(request, { ...process.env });
