// k6 load script for the HTTP fixtures.
//   MODE=close  (default): Connection:close against HttpSrv
//   MODE=ka                 : keep-alive against HttpSrvKA (k6 reuses
//                             connections by default within a VU)
// Usage: k6 run -e PORT=8090 [-e MODE=ka] bench/k6_http.js
import http from 'k6/http';

export const options = {
  vus: 8,
  duration: '10s',
};

export default function () {
  const r = http.get(`http://127.0.0.1:${__ENV.PORT || 8090}/`);
  if (r.status !== 200) { throw new Error('bad status ' + r.status); }
}
