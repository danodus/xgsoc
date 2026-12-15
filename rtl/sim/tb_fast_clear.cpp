#include "Vtb_fast_clear.h"
#include "verilated.h"

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    Vtb_fast_clear* tb = new Vtb_fast_clear;
    while (!Verilated::gotFinish()) {
        tb->clk = 1;
        tb->eval();
        tb->clk = 0;
        tb->eval();
    }
    delete tb;
    return 0;
}
