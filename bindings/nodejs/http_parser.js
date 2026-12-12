'use strict';

const getPrefix = Buffer.from('GET');

function parseGetRequests(buffer) {
  const isGetPrefix = buffer.length < getPrefix.length
    ? getPrefix.subarray(0, buffer.length).equals(buffer)
    : buffer.subarray(0, getPrefix.length).equals(getPrefix);
  if (!isGetPrefix) return { requests: [], remainder: Buffer.alloc(0), isHttp: false };

  const requests = [];
  let consumed = 0;
  while (true) {
    const headerEnd = buffer.indexOf('\r\n\r\n', consumed);
    if (headerEnd < 0) break;
    const end = headerEnd + 4;
    const header = buffer.subarray(consumed, end).toString('latin1');
    requests.push({ isClose: /\r\nconnection:\s*close\s*\r\n/i.test(header) });
    consumed = end;
  }
  return { requests, remainder: buffer.subarray(consumed), isHttp: true };
}

module.exports = { parseGetRequests };
