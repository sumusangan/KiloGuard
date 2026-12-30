package com.ryanheise.just_audio;

import android.os.CountDownTimer;
import androidx.media3.common.Player;
import androidx.media3.exoplayer.ExoPlayer;
import androidx.media3.exoplayer.PlayerMessage;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

// 与应用的单一播放队列同生命周期，切换数据源时只清除片段。
final class PlaybackTools {
    private static MethodChannel events;
    private static ExoPlayer player;
    private static Runnable pause;
    private static CountDownTimer timer;
    private static PlayerMessage loop;
    private static long start, end;
    private static int index;

    static void connect(MethodChannel channel) {
        events = channel;
        channel.setMethodCallHandler(PlaybackTools::handle);
    }

    static void attach(ExoPlayer source, Runnable stop) {
        player = source;
        pause = stop;
    }

    static void detach(ExoPlayer source) {
        if (source != player) return;
        clearLoop();
        player = null;
        pause = null;
    }

    static void close() {
        cancelTimer();
        clearLoop();
        events.setMethodCallHandler(null);
        events = null;
        player = null;
        pause = null;
    }

    private static void cancelTimer() {
        if (timer != null) timer.cancel();
        timer = null;
    }

    private static void sleep(long delay) {
        cancelTimer();
        if (delay == 0) return;
        timer = new CountDownTimer(delay,1000) {
            @Override public void onTick(long left) {
                events.invokeMethod("remaining",(left+999)/1000);
            }
            @Override public void onFinish() {
                timer = null;
                if (pause != null) pause.run();
                events.invokeMethod("expired", null);
            }
        }.start();
    }

    static void clearLoop() {
        if (loop == null) return;
        loop.cancel();
        loop = null;
    }

    static void moved(ExoPlayer source, Player.PositionInfo position) {
        if (loop != null && player == source && (position.mediaItemIndex != index ||
                position.positionMs < start || position.positionMs >= end)) {
            clearLoop();
            events.invokeMethod("cleared",null);
        }
    }

    private static void handle(MethodCall call, MethodChannel.Result result) {
        switch (call.method) {
            case "reset":
                cancelTimer();
                clearLoop();
                break;
            case "sleep":
                Number delay = call.argument("ms");
                sleep(delay.longValue());
                break;
            case "clear":
                clearLoop();
                break;
            case "loop":
                int i = call.argument("index");
                long a = ((Number)call.argument("a")).longValue();
                long b = ((Number)call.argument("b")).longValue();
                if (player == null || player.getCurrentMediaItemIndex()!=i ||
                        a<0 || b-a<500 || b>player.getDuration() || !player.isCurrentMediaItemSeekable()) {
                    result.error("range","当前音轨暂时无法设置该片段",null);
                    return;
                }
                clearLoop();
                start = a;
                end = b;
                index = i;
                player.seekTo(a);
                // 消息重复投递。取消后仍可能有已排队的回调，校验消息身份后再跳转。
                PlayerMessage[] token = new PlayerMessage[1];
                token[0] = player.createMessage((type,payload) -> {
                    if (loop == token[0] && player.getCurrentMediaItemIndex()==index) {
                        player.seekTo(start);
                    }
                }).setLooper(player.getApplicationLooper()).setPosition(i,b)
                    .setDeleteAfterDelivery(false);
                loop = token[0].send();
                break;
            default:
                if (RouteGuard.active != null) RouteGuard.active.panel.handle(call,result);
                else result.error("inactive","播放器未启动",null);
                return;
        }
        result.success(null);
    }
}
