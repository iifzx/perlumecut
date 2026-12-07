cmake_minimum_required(VERSION 3.5.1)
project(ConcatHarmony)

# Concat 引擎预构建库接入官方 native 管线：
# .so 由 Rust 交叉编译产出（port/engine，docs/04），这里把它带进 CMake 输出目录——
# hvigor 会像对待 libentry.so 一样做 strip/打包/模块关联。
#
# 注意（Phase 2 踩坑）：file(COPY) 只在 configure 期执行，hvigor 增量构建
# 不重跑 configure，陈旧副本会一直被打进 HAP（libs/arm64-v8a），真机加载的
# 就是它——表现为「ArkTS 更新了、原生库永远是旧的」。必须用构建期命令，
# copy_if_different + DEPENDS 源文件，源 .so 一变就重拷。
set(ENGINE_SO ${CMAKE_CURRENT_SOURCE_DIR}/../../../../prebuilt/libconcat_harmony.so)
add_custom_target(copy_engine_so ALL
  COMMAND ${CMAKE_COMMAND} -E copy_if_different ${ENGINE_SO} ${CMAKE_LIBRARY_OUTPUT_DIRECTORY}
  DEPENDS ${ENGINE_SO}
  COMMENT "copying prebuilt concat engine .so"
)

# M0 探针：官方 Slint 前端 + i-slint-backend-ohos 的 cdylib（libconcat_ohos.so）。
set(UI_SO ${CMAKE_CURRENT_SOURCE_DIR}/../../../../prebuilt/libconcat_ohos.so)
add_custom_target(copy_ui_so ALL
  COMMAND ${CMAKE_COMMAND} -E copy_if_different ${UI_SO} ${CMAKE_LIBRARY_OUTPUT_DIRECTORY}
  DEPENDS ${UI_SO}
  COMMENT "copying prebuilt Slint front end .so"
)

# ONNX Runtime（r131）：OpenHarmony TPC 的 ORT 1.23.2 以 liblibrary.so 的形式
# 静态带着 C API；另两个是它加载时的依赖（@ohos/aki 的 jsbind 与 libc++）。
set(ORT_DIR ${CMAKE_CURRENT_SOURCE_DIR}/../../../../prebuilt/ort)
foreach(ORT_SO libonnxruntime.so libaki_jsbind.so libc++_shared.so)
  add_custom_target(copy_${ORT_SO} ALL
    COMMAND ${CMAKE_COMMAND} -E copy_if_different ${ORT_DIR}/${ORT_SO} ${CMAKE_LIBRARY_OUTPUT_DIRECTORY}
    DEPENDS ${ORT_DIR}/${ORT_SO}
    COMMENT "copying ${ORT_SO}"
  )
endforeach()
