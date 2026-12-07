package com.durn.mobile

import android.app.Application
import com.durn.mobile.bridge.DurnAsrPackage
import com.durn.mobile.bridge.DurnImePackage
import com.durn.mobile.bridge.DurnSyncPackage
import com.facebook.react.PackageList
import com.facebook.react.ReactApplication
import com.facebook.react.ReactHost
import com.facebook.react.ReactNativeApplicationEntryPoint.loadReactNative
import com.facebook.react.defaults.DefaultReactHost.getDefaultReactHost

class MainApplication : Application(), ReactApplication {

  override val reactHost: ReactHost by lazy {
    getDefaultReactHost(
      context = applicationContext,
      packageList =
        PackageList(this).packages.apply {
          // 启椟同步原生桥接（设备身份 / 发现 / 发送）
          add(DurnSyncPackage())
          // 系统键盘状态与设置入口
          add(DurnImePackage())
          // 本地语音识别（sherpa-onnx）
          add(DurnAsrPackage())
        },
    )
  }

  override fun onCreate() {
    super.onCreate()
    loadReactNative(this)
  }
}
