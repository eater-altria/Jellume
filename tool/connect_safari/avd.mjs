// Only the private URL dispatcher receives the QR. This process only knows
// the dedicated guest's authority and a temporary loopback adb forward.
import { cameraTunnel } from '../../test/support/connect_camera_tunnel.mjs';

const [host, port, guestPort] = process.argv.slice(2);
const tunnel = await cameraTunnel(host, Number(port), Number(guestPort), { localPage: true });
const close = () => tunnel.close();
process.once('SIGTERM', close);
process.stdin.once('end', close).resume();
process.stdout.write(new URL(tunnel.proxy.server).port + '\n');
