#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把官方 tar.gz 归档无损重压缩为 tar.xz，减小应用包体积。

为什么需要这个脚本：
    MongoDB 官方分发的是 gzip 压缩的 tgz。gzip 压缩率低，三个归档合计约 250MB，
    直接随包分发会让 .fpk 体积过大。xz 压缩率显著更高（同样内容约可缩小一半），
    且解压后内容与官方 tar 完全一致——本脚本只替换压缩层，tar 条目
    （路径、权限位、属主、符号链接）原样保留，不经过文件系统落盘。

    解压端要求系统有 xz（fnOS 已内置；MySQL 版应用同样依赖）。

用法：
    python -I scripts/convert-to-xz.py <in.tar.gz> <out.tar.xz> [preset]

    preset 默认 9e（最高压缩，构建慢但只做一次；解压速度不受影响）。
"""

import io
import lzma
import os
import sys
import tarfile

# xz 压缩参数：preset 9 + extreme 标志；解压内存占用与线程由解压器决定
LZMA_FILTERS = None  # 运行时按 preset 生成


def convert(src: str, dst: str, preset: str) -> int:
    """重压缩归档，返回输出文件字节数。"""
    filters = [{"id": lzma.FILTER_LZMA2, "preset": 9}]
    if preset.endswith("e"):
        filters[0]["preset"] |= lzma.PRESET_EXTREME

    entries = []
    with tarfile.open(src, "r:*") as tf:
        for member in tf.getmembers():
            payload = None
            if member.isfile():
                handle = tf.extractfile(member)
                payload = handle.read() if handle is not None else b""
            entries.append((member, payload))

    tmp_path = dst + ".tmp"
    with lzma.open(tmp_path, "wb", format=lzma.FORMAT_XZ, filters=filters) as xz_out:
        with tarfile.open(fileobj=xz_out, mode="w") as tf_out:
            for member, payload in entries:
                if member.isfile():
                    # 重写 size 防御 TarInfo 与实际载荷不一致的异常输入
                    member.size = len(payload)
                    tf_out.addfile(member, io.BytesIO(payload))
                else:
                    tf_out.addfile(member)

    os.replace(tmp_path, dst)
    return os.path.getsize(dst)


def main() -> int:
    if len(sys.argv) < 3:
        print("用法: python -I scripts/convert-to-xz.py <in.tar.gz> <out.tar.xz> [preset]", file=sys.stderr)
        return 2

    src, dst = sys.argv[1], sys.argv[2]
    preset = sys.argv[3] if len(sys.argv) > 3 else "9e"

    if not os.path.isfile(src):
        print(f"输入文件不存在: {src}", file=sys.stderr)
        return 1

    size = convert(src, dst, preset)
    src_mb = os.path.getsize(src) / 1024 / 1024
    dst_mb = size / 1024 / 1024
    print(f"{os.path.basename(src)} ({src_mb:.1f} MB) -> {os.path.basename(dst)} ({dst_mb:.1f} MB)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
