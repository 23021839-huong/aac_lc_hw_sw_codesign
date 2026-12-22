#!/usr/bin/env bash
# =============================================================================
# build_fdk.sh - Áp patch + build FDK-AAC 3.0.0, cài vào ~/my_workspace/AAC/install
#
# Chạy:
#   cd ~/my_workspace/AAC
#   bash scripts/build_fdk.sh            # bản release -> install/
#   bash scripts/build_fdk.sh prof       # bản profile (-g -fno-inline) -> install-prof/
#
# Yêu cầu bố trí thư mục trên server:
#   ~/my_workspace/AAC/Ref_model/fdk-aac-3.0.0/          (source đã giải nén)
#   ~/my_workspace/AAC/patches/fdk-aac-3.0.0_tools_env.patch
# =============================================================================
set -e                                   # gặp lỗi là dừng ngay
GOC=~/my_workspace/AAC
SRC=$GOC/Ref_model/fdk-aac-3.0.0
PATCH=$GOC/patches/fdk-aac-3.0.0_tools_env.patch
CHE_DO=${1:-release}

if [ "$CHE_DO" = prof ]; then
  PREFIX=$GOC/install-prof; BUILD=build-prof
  KIEU=None; CO="-O2 -g -fno-inline -fno-omit-frame-pointer"
else
  PREFIX=$GOC/install; BUILD=build
  KIEU=Release; CO=""
fi

cd $SRC

# Bước 1: áp patch (chỉ áp nếu chưa áp)
#   --dry-run: thử trước, không sửa file
#   -R --dry-run thành công nghĩa là patch ĐÃ được áp từ trước -> bỏ qua
if patch -p1 -R --dry-run -s < $PATCH > /dev/null 2>&1; then
  echo "== Patch da duoc ap tu truoc, bo qua"
else
  patch -p1 --dry-run < $PATCH
  patch -p1 < $PATCH
  echo "== Da ap patch"
fi

# Bước 2: cấu hình cmake
#   Viết theo kiểu cũ (mkdir build; cd build; cmake ..) để chạy được cả với
#   cmake đời cũ trên server (cmake < 3.13 không hiểu "-S . -B build").
#   BUILD_PROGRAMS=ON : build thêm chương trình aac-enc (dòng lệnh)
#   CMAKE_INSTALL_LIBDIR=lib : cài thư viện vào install/lib (không phải lib64)
cmake --version | head -1
rm -rf $BUILD
mkdir $BUILD
cd $BUILD
cmake .. \
  -DCMAKE_INSTALL_PREFIX=$PREFIX \
  -DCMAKE_INSTALL_LIBDIR=lib \
  -DCMAKE_BUILD_TYPE=$KIEU \
  -DCMAKE_C_FLAGS="$CO" \
  -DCMAKE_CXX_FLAGS="$CO" \
  -DBUILD_PROGRAMS=ON

# Bước 3: biên dịch + cài (dùng make, chạy được với mọi bản cmake)
make -j 8
make install

echo "== XONG: $PREFIX/bin/aac-enc"
ls -l $PREFIX/bin/aac-enc
