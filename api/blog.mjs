import { handle } from './_blog.mjs';
export const GET = (request) => handle(request, { ...process.env });
