import assert from 'node:assert/strict';
import { ConnectChannel } from '../../assets/remote/connect-channel.mjs';

let input = '';
for await (const chunk of process.stdin) input += chunk;
const link = new URL(input.trim());
globalThis.location = link;
const events = [];
let socket;
const remote = new ConnectChannel({
  onChange: () => events.push(remote.status),
  createSocket: url => {
    socket = new WebSocket(url, { headers: { Origin: link.origin } });
    return socket;
  },
});
const wait = async predicate => {
  for (let i = 0; i < 500; i++) {
    if (predicate()) return;
    await new Promise(resolve => setTimeout(resolve, 10));
  }
  assert.fail('Timed out waiting for Connect state');
};

try {
  await remote.pair(link.hash.slice(1));
  assert.ok(events.includes('awaitingApproval'));
  assert.equal(remote.status, 'connected');
  assert.ok(!remote.permissions.includes('configuration'));
  assert.ok(!remote.permissions.includes('mediaLaunch'));
  assert.equal(remote.state.navigation.page, 'search');
  await assert.rejects(remote.send('media.play'), {code:'forbidden'});
  await assert.rejects(remote.send('settings.reset'), {code:'unsupported'});
  await remote.send('navigation.key', {key:'right',revision:3});
  await wait(() => remote.state.input);
  const text = '紫罗兰🌸かな한국어';
  const payload = {inputSessionId:'search1', revision:0, text,
    selection:{base:0,extent:text.length}};
  const edit = await remote.send('input.edit', payload);
  await wait(() => remote.state.input.owner === 'mine');
  assert.equal(remote.state.input.currentText, text);
  assert.equal(edit.revision, 1);
  await remote.send('input.submit', {...payload, revision:edit.revision});
  await wait(() => remote.state.playback && !remote.state.input);
  const id = remote.state.playback.playbackId;
  await remote.send('playback.setPlaying', {playbackId:id, playing:false});
  await wait(() => !remote.state.playback.playing);
  assert.equal(remote.state.playback.title, '岛屿');
  // A transport interruption must trigger a fresh handshake and full snapshot.
  socket.close(4000);
  await wait(() => events.includes('reconnecting') && remote.status === 'connected');
  assert.equal(remote.state.playback.playing, false);
  assert.equal(remote.state.playback.title, '岛屿');
} finally {
  await remote.disconnect();
}
