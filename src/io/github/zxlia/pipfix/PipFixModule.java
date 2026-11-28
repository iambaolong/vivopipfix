package io.github.zxlia.pipfix;

import android.util.Log;

import java.lang.reflect.Method;
import java.lang.reflect.Modifier;

import io.github.libxposed.api.XposedInterface;
import io.github.libxposed.api.XposedModule;
import io.github.libxposed.api.XposedModuleInterface;

/**
 * 修复 vivo OriginOS 上「播放视频时直接上滑回桌面，画中画被桌面动画带走」的问题。
 *
 * <p>直接上滑回桌面时，vivo 桌面会为已开启自动进入 PiP 的任务挑选一条专用的 PiP 动画，
 * 该动画与系统 PiP 转场并行驱动同一个任务图层，于是小窗跟着桌面一起被划出屏幕。
 * 上滑悬停进多任务时没有这条专用动画，系统会在桌面转场结束后自行完成 PiP 入场，表现正常。
 *
 * <p>本模块只让桌面放弃这条专用动画（{@code FloatingUtil.isToPip} 返回 false），
 * 回到桌面自己的普通手势动画；PiP 的创建与入场仍完全交给系统原生流程。
 * 不修改应用的 PiP 参数，不注入 SystemUI，也不干预多任务动画的目标列表。
 */
public class PipFixModule extends XposedModule {
    private static final String TAG = "VivoPipFix";
    private static final String LAUNCHER_PACKAGE = "com.bbk.launcher2";
    private static final String FLOATING_PACKAGE =
            "com.android.quickstep.gesture.otheractivity.floating.";
    private static final String FLOATING_UTIL = FLOATING_PACKAGE + "FloatingUtil";
    private static final String SWIPE_ANIMATOR = FLOATING_PACKAGE + "SwipePipToHomeAnimator";
    /** 桌面用它决定回桌面时是否走 PiP 专用动画 */
    private static final String DECISION_METHOD = "isToPip";
    /** 桌面内部另一处读取该判断结果的静态标志，必须与返回值保持一致 */
    private static final String APP_CAN_ENTER_PIP = "appCanEnterPip";

    private String mProcessName = "";

    @Override
    public void onModuleLoaded(XposedModuleInterface.ModuleLoadedParam param) {
        mProcessName = param.getProcessName();
    }

    @Override
    public void onPackageReady(XposedModuleInterface.PackageReadyParam param) {
        if (!LAUNCHER_PACKAGE.equals(param.getPackageName())
                || !LAUNCHER_PACKAGE.equals(mProcessName)) {
            return;
        }
        try {
            installLauncherFix(param.getClassLoader());
        } catch (Exception | LinkageError e) {
            // 桌面改版后可能找不到这些内部成员，此时保留系统原有行为，不影响桌面启动。
            Log.w(TAG, "无法加载回桌面 PiP 挂钩，保留原行为", e);
        }
    }

    private void installLauncherFix(ClassLoader classLoader) throws ClassNotFoundException,
            NoSuchFieldException {
        Class<?> floatingUtil = Class.forName(FLOATING_UTIL, false, classLoader);
        Class<?> swipeAnimator = Class.forName(SWIPE_ANIMATOR, false, classLoader);
        Method decision = findMethod(floatingUtil, DECISION_METHOD, 2);
        if (decision == null || decision.getReturnType() != boolean.class
                || !Modifier.isStatic(decision.getModifiers())) {
            Log.w(TAG, "未找到 vivo 回桌面 PiP 动画判断，保留原行为");
            return;
        }
        java.lang.reflect.Field appCanEnterPip = swipeAnimator.getDeclaredField(APP_CAN_ENTER_PIP);
        appCanEnterPip.setAccessible(true);
        hook(decision).setExceptionMode(XposedInterface.ExceptionMode.PROTECTIVE)
                .intercept(chain -> {
                    Object result = chain.proceed();
                    if (!Boolean.TRUE.equals(result)) {
                        return result;
                    }
                    // 桌面后续动画还会读这个静态标志，必须与返回值一致。
                    appCanEnterPip.setBoolean(null, false);
                    Log.i(TAG, "跳过 vivo 回桌面 PiP 专用动画，交由系统完成入场");
                    return Boolean.FALSE;
                });
        Log.i(TAG, "回桌面 PiP 挂钩已加载");
    }

    /** 按名称与参数个数查找方法，跳过编译器生成的合成方法。 */
    private static Method findMethod(Class<?> type, String name, int parameterCount) {
        for (Class<?> c = type; c != null && c != Object.class; c = c.getSuperclass()) {
            for (Method method : c.getDeclaredMethods()) {
                if (method.getName().equals(name)
                        && method.getParameterCount() == parameterCount
                        && !method.isSynthetic()) {
                    return method;
                }
            }
        }
        return null;
    }
}
