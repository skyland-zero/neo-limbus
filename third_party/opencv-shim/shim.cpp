// automation_opencv_shim: Zig -> OpenCV 模板匹配 extern "C" 边界。
//
// 由 build_opencv_shim.ps1 构建（OpenCV 5.1.0 只链 core+imgproc，去掉
// IPP/OpenCL/FFMPEG，CPU 分发只留 AVX2，静态 CRT，动态链接进本 DLL）。
// 本文件随项目源码编译，产物 DLL 约 5.4 MB（官方全量 opencv_world 为 79.5 MB）。
//
// ABI（Zig 侧 framework/vision/opencv_shim.zig，extern "C" 固定约定）：
//   void* ocv_create(const unsigned char* rgba, int w, int h, int threads)
//       内部 cvtColor RGBA->RGB 并持有；threads=0 用 OpenCV 默认线程数
//   int ocv_update(void* handle, const unsigned char* rgba, int w, int h)
//       复用已有 Hay 的 RGB 缓冲写入新帧（ABI v3）
//   int ocv_match(void* handle, const unsigned char* templRgba, int tw, int th,
//                 int rx, int ry, int rw, int rh,
//                 double* outScore, int* outX, int* outY)
//       templRgba 以 alpha>127 为掩膜；全透明/全不透明走无掩膜路径。旧兼容入口
//   void* ocv_tmpl_create(const unsigned char* rgb, const unsigned char* mask,
//                         int tw, int th)
//       模板预处理一次（RGB + mask），返回不透明句柄（ABI v3）
//   void ocv_tmpl_destroy(void* tmpl)
//   int ocv_match_tmpl(void* handle, void* tmpl, int rx, int ry, int rw, int rh,
//                      double* outScore, int* outX, int* outY)
//   int ocv_count_components(void* handle, void* tmpl, int rx, int ry, int rw, int rh,
//                            double threshold, int* outCount)
//       一次 matchTemplate 求整区结果矩阵，统计 finite(v) < threshold 的 4-连通域数（ABI v4）
//   int ocv_resize(const unsigned char* rgba, int w, int h,
//                  int nw, int nh, unsigned char* out)
//   int ocv_resize_flipped(const unsigned char* rgba, int w, int h,
//                          int nw, int nh, unsigned char* out)
//       输入为倒置源帧；缩放后原地翻转目标行，输出等价于 flipRows+resize（ABI v5）
//   int ocv_crop(const unsigned char* rgba, int w, int h,
//                int x, int y, int cw, int ch, unsigned char* out)
//   int ocv_abi_version()
//   int ocv_set_threads(int threads)   // ABI v6：启动即设全局 OpenCV 线程数
//   void ocv_destroy(void* handle)
#include <opencv2/imgproc.hpp>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <limits>
#include <mutex>
#include <vector>

struct Hay { cv::Mat img3; };
struct Tmpl { cv::Mat img3; cv::Mat mask; };
struct MatchCand { float v; int x; int y; };

static std::mutex g_threads_mu;

// Per-thread scratch buffers backing matchTemplate/flood-fill/NMS so hot loops
// avoid repeated allocations; ocv_trim_thread_scratch() releases them when idle.
thread_local std::vector<float> tl_result_buf;
thread_local std::vector<uint8_t> tl_on;
thread_local std::vector<uint32_t> tl_stack;
thread_local std::vector<MatchCand> tl_cands;
thread_local std::vector<MatchCand> tl_chosen;
thread_local std::vector<uint8_t> tl_suppressed;
thread_local uint8_t tl_supp_gen = 0;

static inline bool rectInBounds(int rx, int ry, int rw, int rh, int cols, int rows) {
    if (rx < 0 || ry < 0 || rw <= 0 || rh <= 0) return false;
    return (int64_t)rx + (int64_t)rw <= (int64_t)cols &&
           (int64_t)ry + (int64_t)rh <= (int64_t)rows;
}

static inline bool tmplFitsInRoi(int tw, int th, int rw, int rh) {
    return tw > 0 && th > 0 && tw <= rw && th <= rh;
}

// Per-thread flat buffer backing CV_32F matchTemplate results so alternating
// ROI sizes never reallocate after reaching the high-water mark.
static cv::Mat borrowResultMat(int rw, int rh, int tw, int th) {
    const int resW = rw - tw + 1;
    const int resH = rh - th + 1;
    const size_t needed = (size_t)resW * (size_t)resH;
    if (tl_result_buf.size() < needed) tl_result_buf.resize(needed);
    return cv::Mat(resH, resW, CV_32F, tl_result_buf.data());
}

static int findMinFinite(const cv::Mat& result, int rx, int ry,
                         double* outScore, int* outX, int* outY) {
    // 手写扫描最小并跳过 NaN/Inf：窗口能量为 0 时结果可能为 NaN，
    // cv::minMaxLoc 在含 NaN 时会漏掉真实最小值（2026-12-13 基准发现）。
    // 先做 float 比较再判 isfinite：NaN/+Inf 直接被 < +inf 拒掉，速度约 2x 且 IEEE-754 等价。
    float minVal = std::numeric_limits<float>::infinity();
    int minX = 0, minY = 0;
    for (int y = 0; y < result.rows; ++y) {
        const float* row = result.ptr<float>(y);
        for (int x = 0; x < result.cols; ++x) {
            const float v = row[x];
            if (v < minVal && std::isfinite(v)) { minVal = v; minX = x; minY = y; }
        }
    }
    *outScore = std::isfinite(minVal) ? (double)minVal : 1e300;
    *outX = rx + minX;
    *outY = ry + minY;
    return 0;
}

extern "C" {

int ocv_abi_version() { return 7; }

// 在首次 resize/匹配前就把 OpenCV 全局线程数设好：默认 12 线程的并行 backend
// 一旦在 ocv_create 之前被 resize 触发就会常驻一批空闲 worker；调用方 load 后
// 立刻调用本函数（ABI v6）即可避免。
int ocv_set_threads(int threads) {
    try {
        std::lock_guard<std::mutex> lk(g_threads_mu);
        cv::setNumThreads(threads);
        return 0;
    } catch (...) {
        return 1;
    }
}

int ocv_update(void* handle, const unsigned char* rgba, int w, int h) {
    try {
        if (handle == nullptr || rgba == nullptr || w <= 0 || h <= 0) return 1;
        Hay* hay = static_cast<Hay*>(handle);
        cv::Mat m4(h, w, CV_8UC4, const_cast<unsigned char*>(rgba));
        cv::cvtColor(m4, hay->img3, cv::COLOR_RGBA2RGB);
        return 0;
    } catch (...) {
        return 3;
    }
}

void* ocv_create(const unsigned char* rgba, int w, int h, int threads) {
    try {
        if (rgba == nullptr || w <= 0 || h <= 0) return nullptr;
        if (threads > 0) {
            std::lock_guard<std::mutex> lk(g_threads_mu);
            cv::setNumThreads(threads);
        }
        Hay* hay = new Hay();
        if (ocv_update(hay, rgba, w, h) != 0) { delete hay; return nullptr; }
        return hay;
    } catch (...) {
        return nullptr;
    }
}

void* ocv_tmpl_create(const unsigned char* rgb, const unsigned char* mask, int tw, int th) {
    try {
        if (rgb == nullptr || mask == nullptr || tw <= 0 || th <= 0) return nullptr;
        Tmpl* t = new Tmpl();
        cv::Mat src(th, tw, CV_8UC3, const_cast<unsigned char*>(rgb));
        src.copyTo(t->img3);
        const size_t n = (size_t)tw * (size_t)th;
        size_t on = 0;
        for (size_t i = 0; i < n; ++i) if (mask[i] != 0) ++on;
        if (on == 0) { delete t; return nullptr; }
        if (on < n) {
            t->mask.create(th, tw, CV_8UC1);
            for (int y = 0; y < th; ++y) {
                unsigned char* row = t->mask.ptr<unsigned char>(y);
                for (int x = 0; x < tw; ++x)
                    row[x] = mask[(size_t)y * tw + x] != 0 ? 255 : 0;
            }
        }
        return t;
    } catch (...) {
        return nullptr;
    }
}

void ocv_tmpl_destroy(void* handle) {
    delete static_cast<Tmpl*>(handle);
}

int ocv_match_tmpl(void* handle, void* tmpl_handle, int rx, int ry, int rw, int rh,
                   double* outScore, int* outX, int* outY) {
    try {
        if (handle == nullptr || tmpl_handle == nullptr || outScore == nullptr ||
            outX == nullptr || outY == nullptr) return 1;
        Hay* hay = static_cast<Hay*>(handle);
        Tmpl* t = static_cast<Tmpl*>(tmpl_handle);
        if (!rectInBounds(rx, ry, rw, rh, hay->img3.cols, hay->img3.rows) ||
            !tmplFitsInRoi(t->img3.cols, t->img3.rows, rw, rh)) return 2;
        cv::Mat roi = hay->img3(cv::Rect(rx, ry, rw, rh));
        cv::Mat result = borrowResultMat(rw, rh, t->img3.cols, t->img3.rows);
        if (t->mask.empty()) cv::matchTemplate(roi, t->img3, result, cv::TM_SQDIFF_NORMED);
        else cv::matchTemplate(roi, t->img3, result, cv::TM_SQDIFF_NORMED, t->mask);
        return findMinFinite(result, rx, ry, outScore, outX, outY);
    } catch (...) {
        return 3;
    }
}

int ocv_count_components(void* handle, void* tmpl_handle, int rx, int ry, int rw, int rh,
                         double threshold, int* outCount) {
    try {
        if (handle == nullptr || tmpl_handle == nullptr || outCount == nullptr) return 1;
        Hay* hay = static_cast<Hay*>(handle);
        Tmpl* t = static_cast<Tmpl*>(tmpl_handle);
        if (!rectInBounds(rx, ry, rw, rh, hay->img3.cols, hay->img3.rows) ||
            !tmplFitsInRoi(t->img3.cols, t->img3.rows, rw, rh)) return 2;
        cv::Mat roi = hay->img3(cv::Rect(rx, ry, rw, rh));
        cv::Mat result = borrowResultMat(rw, rh, t->img3.cols, t->img3.rows);
        if (t->mask.empty()) cv::matchTemplate(roi, t->img3, result, cv::TM_SQDIFF_NORMED);
        else cv::matchTemplate(roi, t->img3, result, cv::TM_SQDIFF_NORMED, t->mask);
        const int gw = result.cols, gh = result.rows;
        if (gw <= 0 || gh <= 0) { *outCount = 0; return 0; }
        // 1-pixel zero-padded uint8 mask keeps the flood-fill working set 4x smaller
        // than float and removes both bounds branches and div/mod per pop.
        const size_t stride = (size_t)gw + 2;
        const size_t padded_h = (size_t)gh + 2;
        const size_t total = stride * padded_h;
        if (total > (size_t)std::numeric_limits<uint32_t>::max()) return 3;
        if (tl_on.size() < total) tl_on.resize(total);
        uint8_t* const on = tl_on.data();
        std::memset(on, 0, stride);
        std::memset(on + (size_t)(gh + 1) * stride, 0, stride);
        for (int y = 0; y < gh; ++y) {
            const float* srow = result.ptr<float>(y);
            uint8_t* orow = on + (size_t)(y + 1) * stride;
            orow[0] = 0;
            orow[gw + 1] = 0;
            for (int x = 0; x < gw; ++x) {
                const float v = srow[x];
                orow[x + 1] = (std::isfinite(v) && (double)v < threshold) ? 1 : 0;
            }
        }
        const uint32_t ustride = (uint32_t)stride;
        tl_stack.clear();
        int count = 0;
        for (int y = 1; y <= gh; ++y) {
            uint8_t* orow = on + (size_t)y * stride;
            for (int x = 1; x <= gw; ++x) {
                if (!orow[x]) continue;
                ++count;
                orow[x] = 0;
                tl_stack.push_back((uint32_t)((size_t)y * stride + (size_t)x));
                while (!tl_stack.empty()) {
                    const uint32_t cur = tl_stack.back();
                    tl_stack.pop_back();
                    if (on[cur + 1]) { on[cur + 1] = 0; tl_stack.push_back(cur + 1); }
                    if (on[cur - 1]) { on[cur - 1] = 0; tl_stack.push_back(cur - 1); }
                    if (on[cur + ustride]) { on[cur + ustride] = 0; tl_stack.push_back(cur + ustride); }
                    if (on[cur - ustride]) { on[cur - ustride] = 0; tl_stack.push_back(cur - ustride); }
                }
            }
        }
        *outCount = count;
        return 0;
    } catch (...) {
        return 3;
    }
}

int ocv_match_all(void* handle, void* tmpl_handle, int rx, int ry, int rw, int rh,
                  double threshold, int max_count,
                  double* outScores, int* outX, int* outY, int* outCount) {
    try {
        if (outCount) *outCount = 0;
        if (handle == nullptr || tmpl_handle == nullptr || outCount == nullptr) return 1;
        if (max_count < 0 || max_count > 256) return 2;
        if (max_count > 0 && (outScores == nullptr || outX == nullptr || outY == nullptr)) return 1;
        if (!(threshold > 0.0) || !std::isfinite(threshold)) return 2;
        Hay* hay = static_cast<Hay*>(handle);
        Tmpl* t = static_cast<Tmpl*>(tmpl_handle);
        if (!rectInBounds(rx, ry, rw, rh, hay->img3.cols, hay->img3.rows) ||
            !tmplFitsInRoi(t->img3.cols, t->img3.rows, rw, rh)) return 2;
        if (max_count == 0) return 0;
        cv::Mat roi = hay->img3(cv::Rect(rx, ry, rw, rh));
        cv::Mat result = borrowResultMat(rw, rh, t->img3.cols, t->img3.rows);
        if (t->mask.empty()) cv::matchTemplate(roi, t->img3, result, cv::TM_SQDIFF_NORMED);
        else cv::matchTemplate(roi, t->img3, result, cv::TM_SQDIFF_NORMED, t->mask);
        const int gw = result.cols, gh = result.rows;
        tl_cands.clear();
        tl_chosen.clear();
        for (int y = 0; y < gh; ++y) {
            const float* row = result.ptr<float>(y);
            for (int x = 0; x < gw; ++x) {
                const float v = row[x];
                if (std::isfinite(v) && (double)v < threshold) tl_cands.push_back({v, x, y});
            }
        }
        const size_t n_cands = tl_cands.size();
        if (n_cands > 0) {
            if (tl_chosen.capacity() < (size_t)max_count) tl_chosen.reserve((size_t)max_count);
            const int tw = t->img3.cols, th = t->img3.rows;
            // For dense candidate sets, an O(1) suppression byte grid avoids O(N * max_count)
            // overlap scans, and chunked nth_element+sort stops as soon as max_count winners
            // are selected (strict total order on (v, y, x) keeps output identical).
            const bool use_supp = (n_cands > (size_t)max_count * 64);
            uint8_t* supp = nullptr;
            uint8_t supp_gen = 0;
            if (use_supp) {
                const size_t grid_n = (size_t)gw * (size_t)gh;
                if (tl_suppressed.size() < grid_n) {
                    tl_suppressed.assign(grid_n, 0);
                    tl_supp_gen = 0;
                }
                if (tl_supp_gen == 255) {
                    std::memset(tl_suppressed.data(), 0, tl_suppressed.size());
                    tl_supp_gen = 0;
                }
                supp_gen = ++tl_supp_gen;
                supp = tl_suppressed.data();
            }
            auto candLess = [](const MatchCand& a, const MatchCand& b) {
                if (a.v != b.v) return a.v < b.v;
                if (a.y != b.y) return a.y < b.y;
                return a.x < b.x;
            };
            size_t lo = 0;
            size_t chunk = std::max<size_t>(1024, (size_t)max_count * 16);
            while (lo < n_cands && (int)tl_chosen.size() < max_count) {
                const size_t hi = (n_cands - lo <= chunk) ? n_cands : (lo + chunk);
                if (hi < n_cands) {
                    std::nth_element(tl_cands.begin() + lo, tl_cands.begin() + hi,
                                     tl_cands.end(), candLess);
                }
                std::sort(tl_cands.begin() + lo, tl_cands.begin() + hi, candLess);
                for (size_t i = lo; i < hi; ++i) {
                    const MatchCand& c = tl_cands[i];
                    if (use_supp) {
                        if (supp[(size_t)c.y * gw + c.x] == supp_gen) continue;
                    } else {
                        bool overlap = false;
                        for (const MatchCand& s : tl_chosen) {
                            if (std::abs(c.x - s.x) < tw && std::abs(c.y - s.y) < th) {
                                overlap = true;
                                break;
                            }
                        }
                        if (overlap) continue;
                    }
                    tl_chosen.push_back(c);
                    if ((int)tl_chosen.size() >= max_count) break;
                    if (use_supp) {
                        const int x0 = std::max(0, c.x - tw + 1);
                        const int x1 = std::min(gw - 1, c.x + tw - 1);
                        const int y0 = std::max(0, c.y - th + 1);
                        const int y1 = std::min(gh - 1, c.y + th - 1);
                        for (int sy = y0; sy <= y1; ++sy) {
                            std::memset(supp + (size_t)sy * gw + x0, supp_gen, (size_t)(x1 - x0 + 1));
                        }
                    }
                }
                lo = hi;
                chunk = (chunk < n_cands / 2) ? (chunk * 2) : n_cands;
            }
        }
        if (tl_cands.capacity() > 65536) {
            std::vector<MatchCand>().swap(tl_cands);
        }
        std::sort(tl_chosen.begin(), tl_chosen.end(), [](const MatchCand& a, const MatchCand& b) {
            if (a.y != b.y) return a.y < b.y;
            return a.x < b.x;
        });
        for (size_t i = 0; i < tl_chosen.size(); ++i) {
            outScores[i] = (double)tl_chosen[i].v;
            outX[i] = rx + tl_chosen[i].x;
            outY[i] = ry + tl_chosen[i].y;
        }
        *outCount = (int)tl_chosen.size();
        return 0;
    } catch (...) {
        if (outCount) *outCount = 0;
        return 3;
    }
}

int ocv_match(void* handle, const unsigned char* templRgba, int tw, int th,
              int rx, int ry, int rw, int rh, double* outScore, int* outX, int* outY) {
    try {
        if (handle == nullptr || templRgba == nullptr || outScore == nullptr ||
            outX == nullptr || outY == nullptr) return 1;
        if (tw <= 0 || th <= 0) return 2;
        Hay* hay = static_cast<Hay*>(handle);
        if (!rectInBounds(rx, ry, rw, rh, hay->img3.cols, hay->img3.rows) ||
            !tmplFitsInRoi(tw, th, rw, rh)) return 2;
        cv::Mat t4(th, tw, CV_8UC4, const_cast<unsigned char*>(templRgba));
        cv::Mat t3;
        cv::cvtColor(t4, t3, cv::COLOR_RGBA2RGB);
        const size_t n = (size_t)tw * (size_t)th;
        cv::Mat mask(th, tw, CV_8UC1);
        size_t maskN = 0;
        for (int y = 0; y < th; ++y) {
            unsigned char* mrow = mask.ptr<unsigned char>(y);
            const unsigned char* srow = templRgba + (size_t)y * (size_t)tw * 4;
            for (int x = 0; x < tw; ++x) {
                const bool on = srow[(size_t)x * 4 + 3] > 127;
                mrow[x] = on ? 255 : 0;
                maskN += on ? 1 : 0;
            }
        }
        if (maskN == 0) return 2;
        cv::Mat roi = hay->img3(cv::Rect(rx, ry, rw, rh));
        cv::Mat result = borrowResultMat(rw, rh, tw, th);
        if (maskN == n) cv::matchTemplate(roi, t3, result, cv::TM_SQDIFF_NORMED);
        else cv::matchTemplate(roi, t3, result, cv::TM_SQDIFF_NORMED, mask);
        return findMinFinite(result, rx, ry, outScore, outX, outY);
    } catch (...) {
        return 3;
    }
}

int ocv_resize(const unsigned char* rgba, int w, int h, int nw, int nh,
               unsigned char* out) {
    try {
        if (rgba == nullptr || out == nullptr || w <= 0 || h <= 0 || nw <= 0 || nh <= 0) return 1;
        if (w == nw && h == nh) {
            if (rgba != out) std::memcpy(out, rgba, (size_t)w * (size_t)h * 4);
            return 0;
        }
        if (rgba == out) return 2;
        cv::Mat src(h, w, CV_8UC4, const_cast<unsigned char*>(rgba));
        cv::Mat dst(nh, nw, CV_8UC4, out);
        cv::resize(src, dst, dst.size(), 0, 0, cv::INTER_CUBIC);
        return 0;
    } catch (...) {
        return 3;
    }
}

static void swapRowsInPlace(unsigned char* buf, int w, int h) {
    const size_t row_bytes = (size_t)w * 4;
    unsigned char tmp[8192];
    for (int y = 0; y < h / 2; ++y) {
        unsigned char* a = buf + (size_t)y * row_bytes;
        unsigned char* b = buf + (size_t)(h - 1 - y) * row_bytes;
        size_t off = 0;
        while (off < row_bytes) {
            const size_t chunk = (row_bytes - off) < sizeof(tmp) ? (row_bytes - off) : sizeof(tmp);
            std::memcpy(tmp, a + off, chunk);
            std::memcpy(a + off, b + off, chunk);
            std::memcpy(b + off, tmp, chunk);
            off += chunk;
        }
    }
}

// 输入是设备原始倒置帧（MuMu capture_display 为 bottom-up）：同尺寸直接按行逆序拷贝，
// 否则直接缩放后翻转目标行，避免先复制/翻转 14.7 MB 全分辨率源帧；输出与 flipRows + ocv_resize 等价。
int ocv_resize_flipped(const unsigned char* rgba, int w, int h, int nw, int nh,
                       unsigned char* out) {
    try {
        if (rgba == nullptr || out == nullptr || w <= 0 || h <= 0 || nw <= 0 || nh <= 0) return 1;
        if (w == nw && h == nh) {
            if (rgba == out) {
                swapRowsInPlace(out, nw, nh);
                return 0;
            }
            const size_t row_bytes = (size_t)nw * 4;
            for (int y = 0; y < nh; ++y) {
                std::memcpy(out + (size_t)y * row_bytes,
                            rgba + (size_t)(h - 1 - y) * row_bytes,
                            row_bytes);
            }
            return 0;
        }
        if (rgba == out) return 2;
        cv::Mat src(h, w, CV_8UC4, const_cast<unsigned char*>(rgba));
        cv::Mat dst(nh, nw, CV_8UC4, out);
        cv::resize(src, dst, dst.size(), 0, 0, cv::INTER_CUBIC);
        swapRowsInPlace(out, nw, nh);
        return 0;
    } catch (...) {
        return 3;
    }
}

int ocv_crop(const unsigned char* rgba, int w, int h, int x, int y, int cw, int ch,
             unsigned char* out) {
    try {
        if (rgba == nullptr || out == nullptr || w <= 0 || h <= 0 || cw <= 0 || ch <= 0) return 1;
        if (!rectInBounds(x, y, cw, ch, w, h)) return 2;
        cv::Mat src(h, w, CV_8UC4, const_cast<unsigned char*>(rgba));
        cv::Mat dst(ch, cw, CV_8UC4, out);
        src(cv::Rect(x, y, cw, ch)).copyTo(dst);
        return 0;
    } catch (...) {
        return 3;
    }
}

void ocv_trim_thread_scratch() {
    std::vector<float>().swap(tl_result_buf);
    std::vector<uint8_t>().swap(tl_on);
    std::vector<uint32_t>().swap(tl_stack);
    std::vector<MatchCand>().swap(tl_cands);
    std::vector<MatchCand>().swap(tl_chosen);
    std::vector<uint8_t>().swap(tl_suppressed);
    tl_supp_gen = 0;
}

void ocv_destroy(void* handle) { delete static_cast<Hay*>(handle); }


static int findMaxFinite(const cv::Mat& result, int rx, int ry,
                         double* outScore, int* outX, int* outY) {
    // Compare before isfinite: NaN fails (v > maxVal) directly without branchy isfinite on every pixel.
    float maxVal = -std::numeric_limits<float>::infinity();
    int maxX = 0, maxY = 0;
    for (int y = 0; y < result.rows; ++y) {
        const float* row = result.ptr<float>(y);
        for (int x = 0; x < result.cols; ++x) {
            const float v = row[x];
            if (v > maxVal && std::isfinite(v)) { maxVal = v; maxX = x; maxY = y; }
        }
    }
    *outScore = std::isfinite(maxVal) ? (double)maxVal : -1.0;
    *outX = rx + maxX;
    *outY = ry + maxY;
    return 0;
}

static int ccoeffSelectNms(const cv::Mat& result, int rx, int ry,
                           double threshold, double min_dist, int max_count,
                           double* outScores, int* outX, int* outY, int* outCount) {
    const int gw = result.cols, gh = result.rows;
    tl_cands.clear();
    tl_chosen.clear();
    for (int y = 0; y < gh; ++y) {
        const float* row = result.ptr<float>(y);
        for (int x = 0; x < gw; ++x) {
            const float v = row[x];
            if ((double)v >= threshold && std::isfinite(v)) tl_cands.push_back({v, x, y});
        }
    }
    const size_t n_cands = tl_cands.size();
    if (n_cands > 0) {
        if (tl_chosen.capacity() < (size_t)max_count) tl_chosen.reserve((size_t)max_count);
        const double md2 = min_dist * min_dist;
        const int radius = (min_dist >= 0.0 && min_dist <= 256.0) ? (int)std::floor(min_dist) : -1;
        const bool use_supp = (radius >= 0 && n_cands > (size_t)max_count * 64);
        uint8_t* supp = nullptr;
        uint8_t supp_gen = 0;
        if (use_supp) {
            const size_t grid_n = (size_t)gw * (size_t)gh;
            if (tl_suppressed.size() < grid_n) {
                tl_suppressed.assign(grid_n, 0);
                tl_supp_gen = 0;
            }
            if (tl_supp_gen == 255) {
                std::memset(tl_suppressed.data(), 0, tl_suppressed.size());
                tl_supp_gen = 0;
            }
            supp_gen = ++tl_supp_gen;
            supp = tl_suppressed.data();
        }
        auto candGreater = [](const MatchCand& a, const MatchCand& b) {
            if (a.v != b.v) return a.v > b.v;
            if (a.y != b.y) return a.y < b.y;
            return a.x < b.x;
        };
        size_t lo = 0;
        size_t chunk = std::max<size_t>(1024, (size_t)max_count * 16);
        while (lo < n_cands && (int)tl_chosen.size() < max_count) {
            const size_t hi = (n_cands - lo <= chunk) ? n_cands : (lo + chunk);
            if (hi < n_cands) {
                std::nth_element(tl_cands.begin() + lo, tl_cands.begin() + hi,
                                 tl_cands.end(), candGreater);
            }
            std::sort(tl_cands.begin() + lo, tl_cands.begin() + hi, candGreater);
            for (size_t i = lo; i < hi; ++i) {
                const MatchCand& c = tl_cands[i];
                if (use_supp) {
                    if (supp[(size_t)c.y * gw + c.x] == supp_gen) continue;
                } else {
                    bool ok = true;
                    for (const MatchCand& s : tl_chosen) {
                        const double dx = (double)(c.x - s.x), dy = (double)(c.y - s.y);
                        if (dx * dx + dy * dy <= md2) { ok = false; break; }
                    }
                    if (!ok) continue;
                }
                tl_chosen.push_back(c);
                if ((int)tl_chosen.size() >= max_count) break;
                if (use_supp) {
                    const int y0 = std::max(0, c.y - radius);
                    const int y1 = std::min(gh - 1, c.y + radius);
                    for (int sy = y0; sy <= y1; ++sy) {
                        const double dy = (double)(sy - c.y);
                        const double rem = md2 - dy * dy;
                        if (rem < 0.0) continue;
                        const int span = (int)std::floor(std::sqrt(rem));
                        const int x0 = std::max(0, c.x - span);
                        const int x1 = std::min(gw - 1, c.x + span);
                        if (x1 >= x0) {
                            std::memset(supp + (size_t)sy * gw + x0, supp_gen, (size_t)(x1 - x0 + 1));
                        }
                    }
                }
            }
            lo = hi;
            chunk = (chunk < n_cands / 2) ? (chunk * 2) : n_cands;
        }
    }
    if (tl_cands.capacity() > 65536) {
        std::vector<MatchCand>().swap(tl_cands);
    }
    for (size_t i = 0; i < tl_chosen.size(); ++i) {
        outScores[i] = (double)tl_chosen[i].v;
        outX[i] = rx + tl_chosen[i].x;
        outY[i] = ry + tl_chosen[i].y;
    }
    *outCount = (int)tl_chosen.size();
    return 0;
}

// Fast zero-copy 1-channel grayscale TM_CCOEFF_NORMED single best match.
int ocv_ccoeff_match_gray(const unsigned char* gray, int w, int h,
                          const unsigned char* t_gray, int tw, int th,
                          int rx, int ry, int rw, int rh,
                          double* outScore, int* outX, int* outY) {
    try {
        if (!gray || !t_gray || !outScore || !outX || !outY || w <= 0 || h <= 0) return 1;
        if (tw <= 0 || th <= 0 || !rectInBounds(rx, ry, rw, rh, w, h) || !tmplFitsInRoi(tw, th, rw, rh)) return 2;
        cv::Mat g(h, w, CV_8UC1, const_cast<unsigned char*>(gray));
        cv::Mat roi = g(cv::Rect(rx, ry, rw, rh));
        cv::Mat tmpl(th, tw, CV_8UC1, const_cast<unsigned char*>(t_gray));
        cv::Mat result = borrowResultMat(rw, rh, tw, th);
        cv::matchTemplate(roi, tmpl, result, cv::TM_CCOEFF_NORMED);
        return findMaxFinite(result, rx, ry, outScore, outX, outY);
    } catch (...) {
        return 3;
    }
}

// Fast zero-copy 1-channel grayscale multi-target TM_CCOEFF_NORMED with Euclidean min_dist NMS.
int ocv_ccoeff_match_all_gray(const unsigned char* gray, int w, int h,
                              const unsigned char* t_gray, int tw, int th,
                              int rx, int ry, int rw, int rh,
                              double threshold, double min_dist, int max_count,
                              double* outScores, int* outX, int* outY, int* outCount) {
    try {
        if (outCount) *outCount = 0;
        if (!gray || !t_gray || !outCount || w <= 0 || h <= 0) return 1;
        if (max_count < 0 || max_count > 512 || min_dist < 0) return 2;
        if (max_count > 0 && (!outScores || !outX || !outY)) return 1;
        if (tw <= 0 || th <= 0 || !rectInBounds(rx, ry, rw, rh, w, h) || !tmplFitsInRoi(tw, th, rw, rh)) return 2;
        if (max_count == 0) return 0;
        cv::Mat g(h, w, CV_8UC1, const_cast<unsigned char*>(gray));
        cv::Mat roi = g(cv::Rect(rx, ry, rw, rh));
        cv::Mat tmpl(th, tw, CV_8UC1, const_cast<unsigned char*>(t_gray));
        cv::Mat result = borrowResultMat(rw, rh, tw, th);
        cv::matchTemplate(roi, tmpl, result, cv::TM_CCOEFF_NORMED);
        return ccoeffSelectNms(result, rx, ry, threshold, min_dist, max_count, outScores, outX, outY, outCount);
    } catch (...) {
        if (outCount) *outCount = 0;
        return 3;
    }
}

// Limbus (AALC-style) grayscale TM_CCOEFF_NORMED single best match (legacy RGBA entry).
int ocv_ccoeff_match(const unsigned char* rgba, int w, int h,
                     const unsigned char* t_rgba, int tw, int th,
                     int rx, int ry, int rw, int rh,
                     int red_blackout,
                     double* outScore, int* outX, int* outY) {
    try {
        if (!rgba || !t_rgba || !outScore || !outX || !outY || w <= 0 || h <= 0) return 1;
        if (tw <= 0 || th <= 0 || !rectInBounds(rx, ry, rw, rh, w, h) || !tmplFitsInRoi(tw, th, rw, rh)) return 2;
        cv::Mat m4(h, w, CV_8UC4, const_cast<unsigned char*>(rgba));
        cv::Mat roi4 = m4(cv::Rect(rx, ry, rw, rh));
        cv::Mat t4(th, tw, CV_8UC4, const_cast<unsigned char*>(t_rgba));
        cv::Mat roi_gray, t_gray;
        if (red_blackout) {
            cv::Mat roi_rgb, hsv;
            cv::cvtColor(roi4, roi_rgb, cv::COLOR_RGBA2RGB);
            cv::cvtColor(roi_rgb, hsv, cv::COLOR_RGB2HSV);
            for (int y = 0; y < hsv.rows; ++y) {
                cv::Vec3b* row = hsv.ptr<cv::Vec3b>(y);
                cv::Vec3b* rrow = roi_rgb.ptr<cv::Vec3b>(y);
                for (int x = 0; x < hsv.cols; ++x) {
                    if ((row[x][0] <= 4 || row[x][0] >= 175) && row[x][1] >= 90) {
                        rrow[x] = cv::Vec3b(0, 0, 0);
                    }
                }
            }
            cv::cvtColor(roi_rgb, roi_gray, cv::COLOR_RGB2GRAY);
        } else {
            cv::cvtColor(roi4, roi_gray, cv::COLOR_RGBA2GRAY);
        }
        cv::cvtColor(t4, t_gray, cv::COLOR_RGBA2GRAY);
        cv::Mat result = borrowResultMat(rw, rh, tw, th);
        cv::matchTemplate(roi_gray, t_gray, result, cv::TM_CCOEFF_NORMED);
        return findMaxFinite(result, rx, ry, outScore, outX, outY);
    } catch (...) {
        return 3;
    }
}

// Multi-target TM_CCOEFF_NORMED with Euclidean min_dist NMS (legacy RGBA entry).
int ocv_ccoeff_match_all(const unsigned char* rgba, int w, int h,
                         const unsigned char* t_rgba, int tw, int th,
                         int rx, int ry, int rw, int rh,
                         double threshold, double min_dist, int max_count,
                         double* outScores, int* outX, int* outY, int* outCount) {
    try {
        if (outCount) *outCount = 0;
        if (!rgba || !t_rgba || !outCount || w <= 0 || h <= 0) return 1;
        if (max_count < 0 || max_count > 512 || min_dist < 0) return 2;
        if (max_count > 0 && (!outScores || !outX || !outY)) return 1;
        if (tw <= 0 || th <= 0 || !rectInBounds(rx, ry, rw, rh, w, h) || !tmplFitsInRoi(tw, th, rw, rh)) return 2;
        if (max_count == 0) return 0;
        cv::Mat m4(h, w, CV_8UC4, const_cast<unsigned char*>(rgba));
        cv::Mat t4(th, tw, CV_8UC4, const_cast<unsigned char*>(t_rgba));
        cv::Mat roi_gray, t_gray;
        cv::cvtColor(m4(cv::Rect(rx, ry, rw, rh)), roi_gray, cv::COLOR_RGBA2GRAY);
        cv::cvtColor(t4, t_gray, cv::COLOR_RGBA2GRAY);
        cv::Mat result = borrowResultMat(rw, rh, tw, th);
        cv::matchTemplate(roi_gray, t_gray, result, cv::TM_CCOEFF_NORMED);
        return ccoeffSelectNms(result, rx, ry, threshold, min_dist, max_count, outScores, outX, outY, outCount);
    } catch (...) {
        if (outCount) *outCount = 0;
        return 3;
    }
}

static int redDotRegionsImpl(const unsigned char* pixels, int w, int h, bool is_bgra,
                             int x1, int y1, int x2, int y2,
                             int r_min, int rg_diff_min, int g_max, int b_max,
                             double min_area, double min_dist, int close_size, int close_iter,
                             int max_count, double* outCx, double* outCy, double* outArea, int* outCount) {
    try {
        if (outCount) *outCount = 0;
        if (!pixels || !outCount || w <= 0 || h <= 0) return 1;
        if (max_count < 0 || max_count > 256) return 2;
        if (max_count > 0 && (!outCx || !outCy || !outArea)) return 1;
        if (x1 < 0 || y1 < 0 || x2 > w || y2 > h || x2 <= x1 || y2 <= y1) return 2;
        const int cw = x2 - x1, ch = y2 - y1;
        cv::Mat mask(ch, cw, CV_8UC1);
        const int r_idx = is_bgra ? 2 : 0;
        const int b_idx = is_bgra ? 0 : 2;
        for (int y = 0; y < ch; ++y) {
            const uint8_t* src = pixels + ((size_t)(y1 + y) * (size_t)w + (size_t)x1) * 4;
            uint8_t* m = mask.ptr<uint8_t>(y);
            for (int x = 0; x < cw; ++x) {
                const uint8_t* p = src + (size_t)x * 4;
                const int R = p[r_idx];
                const int G = p[1];
                const int B = p[b_idx];
                const int maxgb = G > B ? G : B;
                m[x] = (R >= r_min && (R - maxgb) >= rg_diff_min && G <= g_max && B <= b_max) ? 255 : 0;
            }
        }
        if (close_size > 0 && close_iter > 0) {
            cv::Mat kernel = cv::getStructuringElement(cv::MORPH_RECT, cv::Size(close_size, close_size));
            cv::morphologyEx(mask, mask, cv::MORPH_CLOSE, kernel, cv::Point(-1, -1), close_iter);
        }
        cv::Mat labels, stats, centroids;
        int n = cv::connectedComponentsWithStats(mask, labels, stats, centroids);
        struct Reg { double cx, cy, a; };
        std::vector<Reg> regs;
        for (int i = 1; i < n; ++i) {
            int area = stats.at<int>(i, cv::CC_STAT_AREA);
            if ((double)area >= min_area) {
                regs.push_back({centroids.at<double>(i, 0) + (double)x1,
                                centroids.at<double>(i, 1) + (double)y1,
                                (double)area});
            }
        }
        std::sort(regs.begin(), regs.end(), [](const Reg& a, const Reg& b) { return a.a > b.a; });
        std::vector<Reg> merged;
        const double md2 = min_dist * min_dist;
        for (const auto& r : regs) {
            bool ok = true;
            for (const auto& m : merged) {
                double dx = r.cx - m.cx, dy = r.cy - m.cy;
                if (dx * dx + dy * dy <= md2) { ok = false; break; }
            }
            if (!ok) continue;
            merged.push_back(r);
            if ((int)merged.size() >= max_count) break;
        }
        for (size_t i = 0; i < merged.size(); ++i) {
            outCx[i] = merged[i].cx;
            outCy[i] = merged[i].cy;
            outArea[i] = merged[i].a;
        }
        *outCount = (int)merged.size();
        return 0;
    } catch (...) {
        if (outCount) *outCount = 0;
        return 3;
    }
}

// AALC color region matcher on packed RGBA.
int ocv_red_dot_regions(const unsigned char* rgba, int w, int h,
                        int x1, int y1, int x2, int y2,
                        int r_min, int rg_diff_min, int g_max, int b_max,
                        double min_area, double min_dist, int close_size, int close_iter,
                        int max_count, double* outCx, double* outCy, double* outArea, int* outCount) {
    return redDotRegionsImpl(rgba, w, h, false, x1, y1, x2, y2, r_min, rg_diff_min, g_max, b_max,
                             min_area, min_dist, close_size, close_iter, max_count, outCx, outCy, outArea, outCount);
}

// AALC color region matcher directly on packed BGRA (zero swizzle, zero cvtColor alloc).
int ocv_red_dot_regions_bgra(const unsigned char* bgra, int w, int h,
                             int x1, int y1, int x2, int y2,
                             int r_min, int rg_diff_min, int g_max, int b_max,
                             double min_area, double min_dist, int close_size, int close_iter,
                             int max_count, double* outCx, double* outCy, double* outArea, int* outCount) {
    return redDotRegionsImpl(bgra, w, h, true, x1, y1, x2, y2, r_min, rg_diff_min, g_max, b_max,
                             min_area, min_dist, close_size, close_iter, max_count, outCx, outCy, outArea, outCount);
}

// Zero-copy BGRA -> GRAY directly into caller-owned out_gray (no temp Mat, no memcpy, no bbox scan).
int ocv_bgra_to_gray(const unsigned char* bgra, int w, int h, unsigned char* out_gray) {
    try {
        if (!bgra || !out_gray || w <= 0 || h <= 0) return 1;
        cv::Mat m4(h, w, CV_8UC4, const_cast<unsigned char*>(bgra));
        cv::Mat g(h, w, CV_8UC1, out_gray);
        cv::cvtColor(m4, g, cv::COLOR_BGRA2GRAY);
        return 0;
    } catch (...) { return 3; }
}

// Zero-copy RGBA -> GRAY directly into caller-owned out_gray.
int ocv_rgba_to_gray(const unsigned char* rgba, int w, int h, unsigned char* out_gray) {
    try {
        if (!rgba || !out_gray || w <= 0 || h <= 0) return 1;
        cv::Mat m4(h, w, CV_8UC4, const_cast<unsigned char*>(rgba));
        cv::Mat g(h, w, CV_8UC1, out_gray);
        cv::cvtColor(m4, g, cv::COLOR_RGBA2GRAY);
        return 0;
    } catch (...) { return 3; }
}

// RGBA -> GRAY (cv::COLOR_RGBA2GRAY) directly into out_gray and non-zero bbox (x1,y1,x2,y2 exclusive).
int ocv_rgba_to_gray_bbox(const unsigned char* rgba, int w, int h,
                          unsigned char* out_gray, int* bx1, int* by1, int* bx2, int* by2) {
    try {
        if (!rgba || !out_gray || !bx1 || !by1 || !bx2 || !by2 || w <= 0 || h <= 0) return 1;
        cv::Mat m4(h, w, CV_8UC4, const_cast<unsigned char*>(rgba));
        cv::Mat g(h, w, CV_8UC1, out_gray);
        cv::cvtColor(m4, g, cv::COLOR_RGBA2GRAY);
        int minx = w, miny = h, maxx = -1, maxy = -1;
        for (int y = 0; y < h; ++y) {
            const uint8_t* row = out_gray + (size_t)y * (size_t)w;
            for (int x = 0; x < w; ++x) {
                if (row[x] != 0) {
                    if (x < minx) minx = x;
                    if (x > maxx) maxx = x;
                    if (y < miny) miny = y;
                    if (y > maxy) maxy = y;
                }
            }
        }
        if (maxx < 0) { *bx1 = 0; *by1 = 0; *bx2 = 0; *by2 = 0; }
        else { *bx1 = minx; *by1 = miny; *bx2 = maxx + 1; *by2 = maxy + 1; }
        return 0;
    } catch (...) { return 3; }
}

// Resize a gray buffer with AALC rule: ratio<1 -> INTER_AREA, ratio>1 -> INTER_LINEAR.
int ocv_resize_gray(const unsigned char* src, int sw, int sh,
                    unsigned char* dst, int dw, int dh) {
    try {
        if (!src || !dst || sw <= 0 || sh <= 0 || dw <= 0 || dh <= 0) return 1;
        cv::Mat s(sh, sw, CV_8UC1, const_cast<unsigned char*>(src));
        cv::Mat d(dh, dw, CV_8UC1, dst);
        int flags = (dw < sw || dh < sh) ? cv::INTER_AREA : cv::INTER_LINEAR;
        cv::resize(s, d, d.size(), 0, 0, flags);
        return 0;
    } catch (...) { return 3; }
}

// 32F Gaussian blur (sigma=0 -> OpenCV auto sigma) for float edge maps.
int ocv_gaussian_blur_f32(const float* src, int w, int h,
                          float* dst, int ksize, double sigma) {
    try {
        if (!src || !dst || w <= 0 || h <= 0 || ksize <= 0) return 1;
        cv::Mat s(h, w, CV_32FC1, const_cast<float*>(src));
        cv::Mat d(h, w, CV_32FC1, dst);
        cv::GaussianBlur(s, d, cv::Size(ksize, ksize), sigma);
        return 0;
    } catch (...) { return 3; }
}

// 32F INTER_AREA resize (Schemacraft scales edge templates with cv2.INTER_AREA).
int ocv_resize_f32_area(const float* src, int sw, int sh,
                        float* dst, int dw, int dh) {
    try {
        if (!src || !dst || sw <= 0 || sh <= 0 || dw <= 0 || dh <= 0) return 1;
        cv::Mat s(sh, sw, CV_32FC1, const_cast<float*>(src));
        cv::Mat d(dh, dw, CV_32FC1, dst);
        cv::resize(s, d, d.size(), 0, 0, cv::INTER_AREA);
        return 0;
    } catch (...) { return 3; }
}

// 32F TM_CCOEFF_NORMED single best match (zero-copy, skip NaN/Inf).
int ocv_ccoeff_match_gray_f32(const float* gray, int w, int h,
                              const float* t_gray, int tw, int th,
                              int rx, int ry, int rw, int rh,
                              double* outScore, int* outX, int* outY) {
    try {
        if (!gray || !t_gray || !outScore || !outX || !outY || w <= 0 || h <= 0) return 1;
        if (tw <= 0 || th <= 0 || !rectInBounds(rx, ry, rw, rh, w, h) || !tmplFitsInRoi(tw, th, rw, rh)) return 2;
        cv::Mat g(h, w, CV_32FC1, const_cast<float*>(gray));
        cv::Mat roi = g(cv::Rect(rx, ry, rw, rh));
        cv::Mat tmpl(th, tw, CV_32FC1, const_cast<float*>(t_gray));
        cv::Mat result = borrowResultMat(rw, rh, tw, th);
        cv::matchTemplate(roi, tmpl, result, cv::TM_CCOEFF_NORMED);
        return findMaxFinite(result, rx, ry, outScore, outX, outY);
    } catch (...) {
        return 3;
    }
}

// 32F TM_CCOEFF_NORMED multi-target with Euclidean min_dist NMS (>= threshold).
int ocv_ccoeff_match_all_gray_f32(const float* gray, int w, int h,
                                  const float* t_gray, int tw, int th,
                                  int rx, int ry, int rw, int rh,
                                  double threshold, double min_dist, int max_count,
                                  double* outScores, int* outX, int* outY, int* outCount) {
    try {
        if (outCount) *outCount = 0;
        if (!gray || !t_gray || !outCount || w <= 0 || h <= 0) return 1;
        if (max_count < 0 || max_count > 512 || min_dist < 0) return 2;
        if (max_count > 0 && (!outScores || !outX || !outY)) return 1;
        if (tw <= 0 || th <= 0 || !rectInBounds(rx, ry, rw, rh, w, h) || !tmplFitsInRoi(tw, th, rw, rh)) return 2;
        if (max_count == 0) return 0;
        cv::Mat g(h, w, CV_32FC1, const_cast<float*>(gray));
        cv::Mat roi = g(cv::Rect(rx, ry, rw, rh));
        cv::Mat tmpl(th, tw, CV_32FC1, const_cast<float*>(t_gray));
        cv::Mat result = borrowResultMat(rw, rh, tw, th);
        cv::matchTemplate(roi, tmpl, result, cv::TM_CCOEFF_NORMED);
        return ccoeffSelectNms(result, rx, ry, threshold, min_dist, max_count, outScores, outX, outY, outCount);
    } catch (...) {
        if (outCount) *outCount = 0;
        return 3;
    }
}

}  // extern "C"