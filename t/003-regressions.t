use strict;
use warnings;
BEGIN {
    use Cwd qw(abs_path getcwd);
    my $root = abs_path(getcwd());
    $ENV{TEST_NGINX_GD_ROOT} = $root;
    $ENV{TEST_NGINX_RESTY_LUALIB} = "$root/lib";
    my $lua_root = $root;
    $lua_root =~ s/\\/\\\\/g;
    $lua_root =~ s/"/\\"/g;
    $ENV{TEST_NGINX_INIT_BY_LUA} =
        qq{package.path = "$lua_root/lib/?.lua;$lua_root/lib/?/init.lua;" .. package.path};
}
use Test::Nginx::Socket::Lua;

repeat_each(1);
plan tests => repeat_each() * blocks() * 2;
no_long_string();
run_tests();

__DATA__

=== TEST 1: copyRotated accepts fractional centers and guards wrappers
--- config
location /t {
    content_by_lua_block {
        local gd = require "resty.gd"
        local image = require "resty.gd.image"
        local dst = assert(gd.createTrueColor(8, 8))
        local src = assert(gd.createTrueColor(8, 8))

        assert(gd.copyRotated(dst, src, 1.25, 2.5, 0, 0, 8, 8, 45))
        assert(not gd.copyRotated(dst, src, -0.1, 0, 0, 0, 8, 8, 45))
        assert(not gd.copyRotated(dst, src, math.huge, 0, 0, 0, 8, 8, 45))

        local brush = assert(gd.createTrueColor(1, 1))
        local wrapped = assert(image:wrap(dst.im))
        assert(wrapped:setBrush(brush.im))
        wrapped = nil
        collectgarbage("collect")
        collectgarbage("collect")
        assert(dst.im.brush == nil)

        local tile = assert(gd.createTrueColor(1, 1))
        wrapped = assert(image:wrap(dst.im))
        assert(wrapped:setTile(tile.im))
        wrapped = nil
        collectgarbage("collect")
        collectgarbage("collect")
        assert(dst.im.tile == nil)

        -- Destroying owner before wrapper destroy/GC must not touch freed im.
        local owner2 = assert(gd.createTrueColor(4, 4))
        local brush2 = assert(gd.createTrueColor(1, 1))
        local wrapped2 = assert(image:wrap(owner2.im))
        local wrapped3 = assert(image:wrap(owner2.im))
        assert(wrapped2:setBrush(brush2.im))
        assert(wrapped3:setBrush(brush2.im))
        assert(owner2:destroy())
        assert(wrapped2:destroy())
        wrapped3 = nil
        brush2 = nil
        collectgarbage("collect")
        collectgarbage("collect")

        ngx.say("ok")
    }
}
--- request
GET /t
--- response_body
ok
