// The reference PPU holds lcd_clkena and data between enabled clocks.
// Sample the enable before the edge and the registered outputs after it.
template<class Context, class Result>
static inline void capture_lcd_output(Context* ctx, Result* result, bool enabled,
                                      bool valid, bool vsync, unsigned int data) {
    if (vsync && !ctx->prev_lcd_vsync) {
        ctx->lcd_x = 0;
        ctx->lcd_y = 0;
        ctx->frame_count++;
        if (result) result->frames_completed++;
    } else if (enabled && valid && ctx->lcd_y < 144) {
        ctx->framebuffer[ctx->lcd_y * 160 + ctx->lcd_x] = data & 3u;
        if (++ctx->lcd_x == 160) {
            ctx->lcd_x = 0;
            ++ctx->lcd_y;
        }
    }
    ctx->prev_lcd_clkena = valid;
    ctx->prev_lcd_vsync = vsync;
}
