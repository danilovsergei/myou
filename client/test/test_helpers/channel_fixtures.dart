import 'package:myou_protocol/myou_protocol.dart';

const String testChannelA = 'UCaaaaaaaaaaaaaaaaaaaaaa';
const String testChannelB = 'UCbbbbbbbbbbbbbbbbbbbbbb';
const String testChannelC = 'UCcccccccccccccccccccccc';
const String testChannelD = 'UCdddddddddddddddddddddd';

List<WatchedChannelSummary> sampleOrderedChannels({bool aPinned = false, bool bPinned = false}) => [
  WatchedChannelSummary(
    channelId: testChannelA,
    name: 'Alpha Channel',
    watchCount: 40,
    isPinned: aPinned,
    hasNewVideos: true,
    newVideoCount: 2,
  ),
  WatchedChannelSummary(
    channelId: testChannelB,
    name: 'Beta Channel',
    watchCount: 20,
    isPinned: bPinned,
  ),
  const WatchedChannelSummary(
    channelId: testChannelC,
    name: 'Gamma Channel',
    watchCount: 10,
    isSubscribed: true,
  ),
  const WatchedChannelSummary(channelId: testChannelD, name: 'Delta Channel', watchCount: 5),
];
