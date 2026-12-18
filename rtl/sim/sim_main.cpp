// sim_main.cpp
// Copyright (c) 2023-2024 Daniel Cliche
// SPDX-License-Identifier: MIT

#include <SDL.h>

#include <memory>
#include <chrono>
#include <cstring>
#include <deque>
#include <fstream>
#include <sstream>
#include <cstdlib>

#include <verilated.h>
#include <iostream>

// Include model header, generated from Verilating "top.v"
#include "Vtop.h"

#include "sdl_ps2.h"
#include "sdram_model.h"

#define SDRAM_MEM_SIZE (32*1024*1024/2)

const int screen_width = 1024;
const int screen_height = 768;

// 640x480
const int vga_width = 800;
const int vga_height = 525;

double sc_time_stamp()
{
    return 0.0;
}

// Same expand as rgb565_to_rgb888.sv. test_graphite clears to RGB565 0x31A6.
static void rgb565_to_888(uint16_t rgb, uint8_t &r, uint8_t &g, uint8_t &b)
{
    int red = ((rgb >> 11) & 0x1F) * 527 + 23;
    int green = ((rgb >> 5) & 0x3F) * 259 + 33;
    int blue = (rgb & 0x1F) * 527 + 23;
    r = (uint8_t)((red >> 6) & 0xFF);
    g = (uint8_t)((green >> 6) & 0xFF);
    b = (uint8_t)((blue >> 6) & 0xFF);
}

static bool frame_has_picture(const unsigned char *pixels, size_t n, uint8_t br, uint8_t bg, uint8_t bb)
{
    uint8_t gray_r, gray_g, gray_b;
    rgb565_to_888(0x8410, gray_r, gray_g, gray_b);
    int interesting = 0;
    for (size_t i = 0; i + 3 < n; i += 4) {
        uint8_t r = pixels[i];
        uint8_t g = pixels[i + 1];
        uint8_t b = pixels[i + 2];
        bool blank = (r == 0 && g == 0 && b == 0);
        bool background = (r == br && g == bg && b == bb);
        // The boot firmware clears to gray RGB565 0x8410 before the program runs.
        bool boot_gray = (r == gray_r && g == gray_g && b == gray_b);
        if (!blank && !background && !boot_gray && ++interesting > 200)
            return true;
    }
    return false;
}

static bool write_ppm(const char *path, const unsigned char *pixels, int width, int height)
{
    std::ofstream out(path, std::ios::binary);
    if (!out)
        return false;
    out << "P6\n" << width << " " << height << "\n255\n";
    for (int i = 0; i < width * height; ++i) {
        out.put((char)pixels[i * 4]);
        out.put((char)pixels[i * 4 + 1]);
        out.put((char)pixels[i * 4 + 2]);
    }
    return out.good();
}

static bool headless_requested(int argc, char **argv)
{
    for (int i = 1; i < argc; ++i) {
        if (std::strcmp(argv[i], "--headless") == 0 || std::strcmp(argv[i], "+HEADLESS") == 0)
            return true;
    }
    return false;
}

static uint64_t max_cycles_requested(int argc, char **argv)
{
    for (int i = 1; i + 1 < argc; ++i)
    {
        if (std::strcmp(argv[i], "--max-cycles") == 0)
            return std::strtoull(argv[i + 1], nullptr, 0);
    }
    return 0;
}

int main(int argc, char **argv, char **env)
{
    const bool headless = headless_requested(argc, argv);
    const uint64_t max_cycles = max_cycles_requested(argc, argv);
    uint8_t bg_r, bg_g, bg_b;
    rgb565_to_888(0x31A6, bg_r, bg_g, bg_b);

    SDL_Window *window = nullptr;
    SDL_Renderer *renderer = nullptr;
    if (!headless) {
        SDL_Init(SDL_INIT_VIDEO);
        window = SDL_CreateWindow(
            "XGSoC Simulation",
            SDL_WINDOWPOS_UNDEFINED_DISPLAY(1),
            SDL_WINDOWPOS_UNDEFINED,
            screen_width,
            screen_height,
            0);
        renderer = window ? SDL_CreateRenderer(window, -1, SDL_RENDERER_ACCELERATED) : nullptr;
    }

    // Create logs/ directory in case we have traces to put under it
    Verilated::mkdir("logs");


    const size_t pixels_size = vga_width * vga_height * 4;
    unsigned char *pixels = new unsigned char[pixels_size];

    SDL_Texture *texture = renderer ? SDL_CreateTexture(renderer, SDL_PIXELFORMAT_RGBA32, SDL_TEXTUREACCESS_STREAMING, vga_width, vga_height) : nullptr;

    uint16_t *sdram_mem = new uint16_t[SDRAM_MEM_SIZE];
    uint64_t sdram_violations = 0;

    bool restart_model;
    do {

        for (size_t i = 0; i < SDRAM_MEM_SIZE; ++i)
            sdram_mem[i] = 0x0000;
        SdramModel sdram_model(sdram_mem);

        std::ifstream file("program.hex", std::ifstream::in);
        size_t addr = 0;
        std::string str;
        while (std::getline(file, str))
        {
            uint32_t v;
            std::stringstream ss;
            ss << std::hex << str;
            ss >> v;
            //sdram_mem[addr] = v >> 16;
            //sdram_mem[addr + 1] = v & 0xFFFF;
            sdram_mem[addr + 1] = v >> 16;
            sdram_mem[addr] = v & 0xFFFF;
            addr += 2;
        }

        // Construct a VerilatedContext to hold simulation time, etc.
        // Multiple modules (made later below with Vtop) may share the same
        // context to share time, or modules may have different contexts if
        // they should be independent from each other.

        // Using unique_ptr is similar to
        // "VerilatedContext* contextp = new VerilatedContext" then deleting at end.
        const std::unique_ptr<VerilatedContext> contextp{new VerilatedContext};

        // Set debug level, 0 is off, 9 is highest presently used
        // May be overridden by commandArgs argument parsing
        contextp->debug(0);

        // Randomization reset policy
        // May be overridden by commandArgs argument parsing
        contextp->randReset(0);

        // Verilator must compute traced signals
        contextp->traceEverOn(true);

        // Pass arguments so Verilated code can see them, e.g. $value$plusargs
        // This needs to be called before you create any model
        contextp->commandArgs(argc, argv);

        restart_model = false;

        // Construct the Verilated model, from Vtop.h generated from Verilating "top.v".
        // Using unique_ptr is similar to "Vtop* top = new Vtop" then deleting at end.
        // "TOP" will be the hierarchical name of the module.
        const std::unique_ptr<Vtop> top{new Vtop{contextp.get(), "TOP"}};

        // Set Vtop's input signals
        top->reset_i = 1;
        top->clk = 0;

        SDL_Event e;
        bool quit = false;

        auto tp_frame = std::chrono::high_resolution_clock::now();
        auto tp_clk = std::chrono::high_resolution_clock::now();
        auto tp_now = std::chrono::high_resolution_clock::now();
        std::chrono::duration<double> duration_clk;

        unsigned int frame_counter = 0;
        bool was_vsync = false;

        size_t pixel_index = 0;

        std::deque<uint8_t> ps2_keys;

        top->clk = 0;
        top->clk_sdram = 0;

        int clk_counter = 0;
        uint64_t cpu_cycles = 0;

        bool manual_reset = false;

        while (!contextp->gotFinish() && !quit)
        {
            bool toggle_clk = !(clk_counter & 0x1);
            bool toggle_clk_sdram = true;

            clk_counter++;

            if (!toggle_clk_sdram && !toggle_clk)
                continue;

            if (toggle_clk_sdram)
                top->clk_sdram = !top->clk_sdram;

            if (toggle_clk)
                top->clk = !top->clk;

            // The chip sees the inverted clock, so it samples on the falling
            // edge of clk_sdram, half a cycle after the controller launched.
            if (!top->clk_sdram) {
                SdramPins pins;
                pins.cs_n = top->sdram_cs_n_o;
                pins.ras_n = top->sdram_ras_n_o;
                pins.cas_n = top->sdram_cas_n_o;
                pins.we_n = top->sdram_we_n_o;
                pins.ba = top->sdram_ba_o;
                pins.a = top->sdram_a_o;
                pins.dqm = top->sdram_dqm_o;
                pins.dq = top->sdram_dq_io;
                const int dq = sdram_model.step(pins);
                if (dq >= 0)
                    top->sdram_dq_io = (uint16_t)dq;
            }

            // if posedge clk
            if (toggle_clk && top->clk) {
                if (max_cycles && ++cpu_cycles >= max_cycles) {
                    std::cerr << "Reached max cycles " << max_cycles << "\n";
                    quit = true;
                }
                if (top->uart_write_o) {
                    putchar(top->uart_data_o);
                    fflush(stdout);
                }
                
                if (top->ps2_kbd_strobe_i) {
                    top->ps2_kbd_strobe_i = 0;

                } else {
                    if (ps2_keys.size() > 0) {
                        top->ps2_kbd_code_i = ps2_keys.back();
                        top->ps2_kbd_strobe_i = 1;
                        ps2_keys.pop_back();
                    }
                }

                if (manual_reset) {
                    top->reset_i = 1;
                } else {
                    if (contextp->time() > 1 && contextp->time() < 10) {
                        top->reset_i = 1; // Assert reset
                    } else {
                        top->reset_i = 0; // Deassert reset
                    }
                }

                // Update video display
                if (was_vsync && top->vga_vsync)
                {
                    pixel_index = 0;
                    was_vsync = false;
                }

                pixels[pixel_index] = top->vga_r;
                pixels[pixel_index + 1] = top->vga_g;
                pixels[pixel_index + 2] = top->vga_b;
                pixels[pixel_index + 3] = 255;
                pixel_index = (pixel_index + 4) % (pixels_size);

                static uint8_t last_display = 0xFF;
                if (top->display_o != last_display) {
                    printf("LED: %02x\n", top->display_o);
                    last_display = top->display_o;
                }

                if (!top->vga_vsync && !was_vsync)
                {
                    was_vsync = true;
                    if (headless) {
                        static unsigned vga_frames = 0;
                        vga_frames++;
                        std::cout << "frame " << vga_frames << "\n";
                        if (frame_has_picture(pixels, pixels_size, bg_r, bg_g, bg_b)) {
                            if (!write_ppm("frame.ppm", pixels, vga_width, vga_height)) {
                                std::cerr << "failed to write frame.ppm\n";
                                return 1;
                            }
                            std::cout << "wrote frame.ppm at sim time " << contextp->time()
                                      << " vga " << vga_frames << "\n";
                            quit = true;
                        }
                    }
                    if (texture) {
                        void *p;
                        int pitch;
                        SDL_LockTexture(texture, NULL, &p, &pitch);
                        assert(pitch == vga_width * 4);
                        memcpy(p, pixels, vga_width * vga_height * 4);
                        SDL_UnlockTexture(texture);
                    }
                }
            }

            tp_now = std::chrono::high_resolution_clock::now();
            std::chrono::duration<double> duration_frame = tp_now - tp_frame;

            if (contextp->time() % 2000000 == 0)
            {
                duration_clk = tp_now - tp_clk;
                tp_clk = tp_now;
            }

            if (window && duration_frame.count() >= 1.0 / 60.0)
            {
                while (SDL_PollEvent(&e))
                {
                    if (e.type == SDL_QUIT)
                    {
                        quit = true;
                    }
                    else if (e.type == SDL_KEYUP)
                    {
                        switch (e.key.keysym.sym)
                        {
                        case SDLK_F1:
                            std::cout << "Reset released\n";
                            manual_reset = false;
                            break;
                        case SDLK_F12:
                            quit = true;
                            restart_model = true;
                            break;
                        default:
                            {
                                uint8_t out[MAX_PS2_CODE_LEN];
                                int n = ps2_encode(e.key.keysym.scancode, false, out);
                                for (int i = 0; i < n; ++i)
                                    ps2_keys.emplace_front(out[i]);
                                break;
                            }
                        }
                    }
                    else if (e.type == SDL_KEYDOWN)
                    {
                        if (e.key.repeat == 0)
                        {
                            switch (e.key.keysym.sym)
                            {
                            case SDLK_F1:
                                std::cout << "Reset pressed\n";
                                manual_reset = true;
                                break;                                
                            case SDLK_F12:
                                std::cout << "Reset context\n";
                                break;
                            default:
                                {
                                    uint8_t out[MAX_PS2_CODE_LEN];
                                    int n = ps2_encode(e.key.keysym.scancode, true, out);
                                    for (int i = 0; i < n; ++i)
                                        ps2_keys.emplace_front(out[i]);
                                    break;
                                }
                            }
                        }
                    }
                }

                int draw_w, draw_h;
                SDL_GL_GetDrawableSize(window, &draw_w, &draw_h);

                int scale_x, scale_y;
                scale_x = draw_w / screen_width;
                scale_y = draw_h / screen_height;

                SDL_SetRenderDrawColor(renderer, 0, 0, 0, SDL_ALPHA_OPAQUE);
                SDL_RenderClear(renderer);

                if (frame_counter % 100 == 0)
                {
                    std::cout << "Clk speed: " << 1.0 / (duration_clk.count()) << " MHz\n";
                }

                tp_frame = tp_now;
                frame_counter++;

                // Read outputs
                //VL_PRINTF("[%" VL_PRI64 "d] clk=%x rstl=%x led=%02x\n",
                //          contextp->time(), top->clk, top->reset_l, top->led);

                SDL_Rect vga_r = {0, scale_x * (screen_height - vga_height - 1), scale_x * vga_width, scale_y * vga_height};
                SDL_RenderCopy(renderer, texture, NULL, &vga_r);

                int x = 0;
                int y = 0;
                for (int i = 7; i >= 0; --i)
                {
                    SDL_Rect r{scale_x * x, scale_y * y, scale_x * 50, scale_y * 50};
                    SDL_SetRenderDrawColor(renderer, 30, (top->display_o >> i) & 1 ? 255 : 30, 30, 255);
                    SDL_RenderFillRect(renderer, &r);
                    x += 60;
                }

                SDL_RenderPresent(renderer);
            }

            contextp->timeInc(1);
            top->eval();

            // if (contextp->time() > 20000000) {
            //     std::cout << "Simulation timeout (10M cycles)\n";
            //     quit = true;
            // }

        }

        // Final model cleanup
        top->final();
        sdram_model.report(stdout);
        sdram_violations += sdram_model.violations();
    } while (restart_model);

    delete[] sdram_mem;

    if (texture) SDL_DestroyTexture(texture);

    delete[] pixels;

    if (window) SDL_DestroyWindow(window);
    if (!headless) SDL_Quit();

    // A headless run is a test: SDRAM protocol violations fail it.
    return (headless && sdram_violations) ? 3 : 0;
}
