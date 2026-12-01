<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# Standalone aapt2 (Android, bionic, arm64-v8a)

Воспроизводимая сборка `aapt2` из исходников AOSP вне дерева AOSP: базой
служит [termux/android-build-tools](https://github.com/termux/android-build-tools)
(ветка `16.0.0.4`, тег AOSP `android-16.0.0_r4`), кросс-компиляция Android NDK
(bionic). Все сторонние зависимости собираются статикой; на выходе —
один самодостаточный бинарник `out/arm64-v8a/aapt2` в рабочей папке, который
можно класть в `jniLibs` Android-приложения (по образцу `libproot.so`).

## Сборка

Требования: git, Android SDK с NDK `28.2.13676358` и cmake `3.31.6`
(пути переопределяются переменными `AAPT2_SDK` и `AAPT2_ROOT`).

```bat
aapt2\build_arm64.bat
```

Скрипт сам: скачивает host-protoc 25.3, клонирует
android-build-tools с сабмодулями AOSP и исходники зависимостей, применяет
апстримные и локальные патчи (`local-patches\`), собирает зависимости
статикой и линкует `aapt2`. Повторный запуск безопасен: пропускает уже
сделанные шаги. Результат: `%AAPT2_ROOT%\out\%AAPT2_ABI%\aapt2`
(по умолчанию `C:\aapt2-build\out\arm64-v8a\aapt2`, путь обязан быть без
не-ASCII символов).

Примеры версий компонентов: zlib 1.3.1, libpng 1.6.45, expat 2.6.4,
fmt 11.1.4, googletest 1.15.2, protobuf 25.3 (host-protoc 25.3).

## Как подгрузить в проект (например, vm-lab)

Продукт сборки — один файл: `%AAPT2_ROOT%\out\arm64-v8a\aapt2`
(~5.6 МБ, для arm64-v8a; для x86_64 — `out\x86_64\aapt2` при
`set AAPT2_ABI=x86_64` перед запуском скрипта).

1. **Упаковка в APK.** Скопировать бинарь в jniLibs под обязательным
   именем `lib*.so` (иначе AGP не упакует, а Android не замапит
   исполняемым — других исполняемых мест в APK нет):

   ```
   out/arm64-v8a/aapt2  ->  app/src/main/jniLibs/arm64-v8a/libaapt2.so
   out/x86_64/aapt2     ->  app/src/main/jniLibs/x86_64/libaapt2.so
   ```

   Бинарь кладётся как есть (переименование только суффикса), `chmod`
   внутри APK не нужен — право на исполнение даёт расположение в
   `lib/<abi>`. В `build.gradle.kts` должно быть
   `packaging { jniLibs { useLegacyPackaging = true } }`, чтобы файл
   извлекался на диск (в vm-lab уже так).

2. **Установка на устройстве** (по образцу `VmEngine.installProot()`):
   при первом запуске скопировать из `applicationInfo.nativeLibraryDir`
   (`libaapt2.so`) в `filesDir` (например `filesDir/vm/bin/aapt2`) и
   выставить `setExecutable(true, false)`.

3. **Проверка до интеграции** (эмулятор или устройство, arm64):

   ```bash
   adb push out/arm64-v8a/aapt2 /data/local/tmp/aapt2
   adb shell "chmod 755 /data/local/tmp/aapt2 && /data/local/tmp/aapt2 version"
   # Android Asset Packaging Tool (aapt) 2.20-android-16.0.0_r4
   ```

4. **Ограничения.** Минимальная версия Android — 11 (API 30). При
   `targetSdk >= 29` exec из `filesDir` запрещён (W^X) — запускать так же,
   как proot: либо targetSdk 28, либо исполнять из `nativeLibraryDir`.

## Проверено

```
$ ./aapt2 version
Android Asset Packaging Tool (aapt) 2.20-android-16.0.0_r4
```

Smoke-тест на эмуляторе (API 36, arm64-бинарь через трансляцию):
`aapt2 compile --dir res -o res.zip` + `aapt2 link -o smoke.apk ...` —
успешно; в APK корректные бинарные `AndroidManifest.xml` и `resources.arsc`.

Динамические зависимости (всё остальное — статически): `liblog.so`
(публичная системная библиотека; у бинарей Termux так же), `libm`, `libdl`,
`libc` (bionic). Минимальная версия Android: **11 (API 30)** — платформа
сборки `android-30`, т.к. libbase/liblog используют функции liblog API 30
(`__android_log_set_minimum_priority` и др.).

## Локальные патчи (local-patches/)

Поверх апстримных патчей termux, в порядке применения:

1. `0001-abt-main-build-fixes.patch` — правки CMake-слоя:
   - `BISON`/`FLEX` опциональны (нужны только aidl, которого на Windows
     без них не собрать; aapt2 не требует);
   - `pkg-config` опционален — fallback на `find_package(PNG)` с алиасом
     `PkgConfig::libpng`;
   - `vendor/libincfs.cmake`: добавлен недостающий include-путь
     `incremental_delivery/incfs/include` (`incfs_inline.h`);
   - `vendor/liblog.cmake`: добавлены `logd_writer.cpp` и `pmsg_writer.cpp`
     (символы `LogdWrite`/`PmsgWrite`, без них aapt2 не линкуется);
   - `vendor/libziparchive.cmake`: `-lz` заменён на `ZLIB::ZLIB`, чтобы
     линковалась статическая `libz.a`, а не стаб `libz.so` из sysroot NDK;
   - `vendor/libandroidfw.cmake`: добавлены include-пути
     `native/libs/binder/include` и `native/include/binder`
     (`binder/TextOutput.h`).
2. `0002-liblog-api37-fallback.patch` —
   `vendor/logging/liblog/logger_write.cpp`:
   `__android_log_logd_logger_with_timestamp` объявлен только с API 37;
   при сборке с `__ANDROID_API__ < 37` используется fallback через обычный
   logd-логгер (доступен с API 24).
3. `0003-libutils-no-vndksupport.patch` — `vendor/core/libutils/misc.cpp`:
   `vndksupport/linker.h` отсутствует в vendor-NDK; под флагом
   `-DKW_STANDALONE_NO_VNDKSUPPORT` (задаётся в скрипте) sphal-загрузка
   libutils заменена на `dlopen`/вырезана — для standalone-тулзы не нужна.
4. `0004-incfs-stubs.patch` — новый
   `vendor/incremental_delivery/incfs/util/incfs_stubs.cpp`: no-op
   реализации `IncFs_IsIncFsFd`/`IncFs_IsFullyLoaded*`; aapt2 не читает
   IncFs-файлы, поэтому проверка `map_ptr` корректно отключается
   (иначе — неопределённые символы при линковке на Android).

## Известные грабли

- **protoc не принимает пути с кириллицей** (`C:\Users\Владимир\...`):
  рабочая папка должна быть на пути без не-ASCII символов
  (`C:\aapt2-build` по умолчанию).
- Локальные патчи — bare-diff'ы (`git diff`), применяются через `git apply`
  (не `git am`: свежие версии git не распознают патчи без mail-заголовка);
  идемпотентность достигается обратной проверкой `git apply --reverse
  --check`, поэтому повторный запуск скрипта не падает.
- Системные (host) библиотеки подмешиваться не должны: всё, что находится
  через find_package/pkg-config, берётся из собранного `deps-arm64`
  (`CMAKE_FIND_ROOT_PATH`); установленные `.so` зависимостей удаляются,
  чтобы линкер не выбрал их вместо `.a`.
- Симлинки в AOSP-деревьях при копировании на Windows ломаются — в
  клонированном workspace их трогать не нужно, скрипт клонирует через git.
