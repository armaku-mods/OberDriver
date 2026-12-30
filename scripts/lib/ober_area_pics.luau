--!strict
-- Keys of the game's own UI pictures, per area label: its lettering (512 x 128) and a photo with the part of it to
-- show. Only the keys are ours; the pictures stay in the game.
export type Photo = { key: string, u1: number, v1: number, u2: number, v2: number }
export type Logo = { key: string, u1: number, u2: number, scale: number?, down: number? }
export type Own = { x: number, y: number, w: number }
export type Word = { x: number, y: number, w: number, up: number, colour: { number } }
export type Area = { logo: Logo?, own: Own?, word: Word?, photo: Photo? }
return {
    STREETS = "0xD2786FC920401AFC", -- vise-validate: ignore
    areas = {
        [0x7AFD4B35] = { logo = { key = "0xCB7A0D546F6ECDA3", u1 = 0.0176, u2 = 0.984 }, photo = { key = "0xD159A2B58C16800D", u1 = 0, v1 = 0.1, u2 = 0.72, v2 = 0.654 } }, -- vise-validate: ignore
        [0x36F4173E] = { logo = { key = "0xF93BDC368E73D00C", u1 = 0.0195, u2 = 0.984 }, photo = { key = "0x17D7AD5F6B9DF21D", u1 = 0.35, v1 = 0.42, u2 = 1, v2 = 0.92 } }, -- vise-validate: ignore
        [0xCDCA5611] = { logo = { key = "0xEE60F35BC42616F7", u1 = 0.0234, u2 = 0.979 }, photo = { key = "0xF946DE3B84E21D34", u1 = 0.17, v1 = 0.15, u2 = 0.89, v2 = 0.704 } }, -- vise-validate: ignore
        [0x95228F71] = { logo = { key = "0x080585DE38407E06", u1 = 0.131, u2 = 0.869 }, photo = { key = "0x694463D9E93C59A6", u1 = 0, v1 = 0.05, u2 = 0.72, v2 = 0.604 } }, -- vise-validate: ignore
        [0x60E39D50] = { logo = { key = "0x7DD2C970D6A88D86", u1 = 0.0996, u2 = 0.891 }, photo = { key = "0xA13793E132DFDE3A", u1 = 0.3, v1 = 0, u2 = 1, v2 = 0.538 } }, -- vise-validate: ignore
        [0x4CEC5455] = { logo = { key = "0xEDF0A60BEC9C0876", u1 = 0.0176, u2 = 0.986 }, photo = { key = "0x3A92A865CB4C8643", u1 = 0.15, v1 = 0.12, u2 = 0.87, v2 = 0.674 } }, -- vise-validate: ignore
        [0x315DEA54] = { logo = { key = "0x99E34586CBB52F01", u1 = 0.0176, u2 = 0.982 }, photo = { key = "0xB01C3D40B0CCF6A8", u1 = 0.2, v1 = 0.1, u2 = 1, v2 = 0.715 } }, -- vise-validate: ignore
        [0x3449F4D2] = { logo = { key = "0x4680EF79851DD782", u1 = 0.082, u2 = 0.918 }, photo = { key = "0x7495BDF93460BBD2", u1 = 0.2, v1 = 0.1, u2 = 1, v2 = 0.715 } }, -- vise-validate: ignore
        [0x1648C4D5] = { logo = { key = "0x607F300491EB0ADE", u1 = 0.0176, u2 = 0.986 }, photo = { key = "0x8A4BC2E8C32C52C5", u1 = 0.05, v1 = 0, u2 = 0.75, v2 = 0.538 } }, -- vise-validate: ignore
        [0x3A23E5F9] = { logo = { key = "0xEC42E55E7EA8717B", u1 = 0.0195, u2 = 0.986 }, photo = { key = "0x8155308AE4C7F366", u1 = 0.25, v1 = 0.1, u2 = 1, v2 = 0.677 } }, -- vise-validate: ignore
        [0x9D36AE72] = { logo = { key = "0xC110EFD8ACEC2980", u1 = 0.0273, u2 = 0.986 }, photo = { key = "0x62C3DAC8A52703ED", u1 = 0.34, v1 = 0, u2 = 1, v2 = 0.508 } }, -- vise-validate: ignore
        [0x98D3A2E8] = { logo = { key = "0x124D6CB48B701124", u1 = 0.191, u2 = 0.809, down = 7 }, word = { x = 2, y = 320, w = 66, up = 51.4, colour = { 225, 85, 120 } }, photo = { key = "0x72734D84ADC93C76", u1 = 0.05, v1 = 0.1, u2 = 1, v2 = 0.831 } }, -- vise-validate: ignore
        [0x77E6FFE0] = { logo = { key = "0xFBBD5EE9C9880225", u1 = 0.146, u2 = 0.855, scale = 1.3 }, photo = { key = "0x85444C245F387384", u1 = 0, v1 = 0.2, u2 = 0.72, v2 = 0.754 } }, -- vise-validate: ignore
        [0x56479F41] = { logo = { key = "0x7DB7CE9E6DD2BB9D", u1 = 0.223, u2 = 0.779, scale = 1.3 }, photo = { key = "0x4517DDAAD3E8A856", u1 = 0, v1 = 0.05, u2 = 0.85, v2 = 0.704 } }, -- vise-validate: ignore
        [0x99240D99] = { logo = { key = "0x8397D7E168E7C775", u1 = 0.0195, u2 = 0.979 }, photo = { key = "0x06CE8F458FB0F32E", u1 = 0.4, v1 = 0.3, u2 = 1, v2 = 0.762 } }, -- vise-validate: ignore
        [0xDA21C37F] = { logo = { key = "0xA7946F7D5A7E876B", u1 = 0.0312, u2 = 0.979 }, photo = { key = "0x060087AE7D5628FA", u1 = 0.35, v1 = 0.2, u2 = 1, v2 = 0.7 } }, -- vise-validate: ignore
        [0xEB967610] = { own = { x = 5, y = 0, w = 246 }, photo = { key = "0x09ED8DABCDC5B3BE", u1 = 0.05, v1 = 0, u2 = 0.95, v2 = 0.692 } }, -- vise-validate: ignore
        [0xCEAB92E1] = { own = { x = 5, y = 64, w = 246 }, photo = { key = "0xEB848F1743ADC448", u1 = 0.1, v1 = 0.18, u2 = 0.82, v2 = 0.734 } }, -- vise-validate: ignore
        [0xE4A8B377] = { logo = { key = "0x2A580DE48F5EF463", u1 = 0.0195, u2 = 0.982 }, photo = { key = "0xE2ED63A7E68FEA5B", u1 = 0.05, v1 = 0.02, u2 = 0.8, v2 = 0.597 } }, -- vise-validate: ignore
        [0xC5D26D93] = { logo = { key = "0x4EC061F40A14A276", u1 = 0.0234, u2 = 0.979, down = 7 }, word = { x = 258, y = 320, w = 52, up = 43.9, colour = { 190, 150, 125 } }, photo = { key = "0x9EFA20166D14CF98", u1 = 0.1, v1 = 0.15, u2 = 0.82, v2 = 0.704 } }, -- vise-validate: ignore
        [0xE791B84C] = { logo = { key = "0x7211AECB8ED95570", u1 = 0.0176, u2 = 0.982 }, photo = { key = "0x82D493BC1A878CBB", u1 = 0.05, v1 = 0.08, u2 = 0.77, v2 = 0.634 } }, -- vise-validate: ignore
        [0x611C48FE] = { own = { x = 4, y = 128, w = 246 }, photo = { key = "0x1B58E4CDA51F3DEC", u1 = 0, v1 = 0.08, u2 = 0.72, v2 = 0.634 } }, -- vise-validate: ignore
        [0xD49D99BD] = { logo = { key = "0xC110EFD8ACEC2980", u1 = 0.336, u2 = 0.986, scale = 1.3 }, photo = { key = "0x951A847EBE2F2CE0", u1 = 0.1, v1 = 0.2, u2 = 0.82, v2 = 0.754 } }, -- vise-validate: ignore
        [0xF8664824] = { logo = { key = "0x30CB5FD3B1FA8D34", u1 = 0.0176, u2 = 0.982 }, photo = { key = "0x5C3DACB77F065491", u1 = 0, v1 = 0, u2 = 0.72, v2 = 0.554 } }, -- vise-validate: ignore
        [0x6FB6913C] = { own = { x = 297, y = 128, w = 174 }, photo = { key = "0x242744A2BFFD0E8D", u1 = 0.12, v1 = 0.15, u2 = 0.84, v2 = 0.704 } }, -- vise-validate: ignore
        [0xB656BA05] = { own = { x = 516, y = 128, w = 246 }, photo = { key = "0x586D41F992089F9E", u1 = 0.25, v1 = 0.08, u2 = 1, v2 = 0.657 } }, -- vise-validate: ignore
        [0xA190AD96] = { logo = { key = "0xB7357F7F2AEC1E2D", u1 = 0.0762, u2 = 0.924 }, photo = { key = "0x252752CF13884AA5", u1 = 0.05, v1 = 0.2, u2 = 0.77, v2 = 0.754 } }, -- vise-validate: ignore
        [0x2508E837] = { logo = { key = "0x3677E0749B30A4F6", u1 = 0.113, u2 = 0.885, down = 7 }, word = { x = 770, y = 256, w = 66, up = 51.4, colour = { 225, 130, 10 } }, photo = { key = "0x125A89CA430AB8B7", u1 = 0.15, v1 = 0.18, u2 = 0.87, v2 = 0.734 } }, -- vise-validate: ignore
        [0xD2C59FEE] = { logo = { key = "0xCB7A0D546F6ECDA3", u1 = 0.0176, u2 = 0.984, down = 7 }, word = { x = 770, y = 256, w = 66, up = 43.1, colour = { 200, 205, 190 } }, photo = { key = "0x283A553979F1DE05", u1 = 0, v1 = 0.2, u2 = 1, v2 = 0.585 } }, -- vise-validate: ignore
        [0x04DD6BA1] = { logo = { key = "0x297D0261C5280619", u1 = 0.0195, u2 = 0.98, down = 7 }, word = { x = 770, y = 256, w = 66, up = 51.8, colour = { 95, 165, 210 } }, photo = { key = "0x1091464BCC65F184", u1 = 0, v1 = 0.18, u2 = 0.76, v2 = 0.472 } }, -- vise-validate: ignore
        [0x2FA4C8DF] = { own = { x = 518, y = 192, w = 246 }, photo = { key = "0x057B8C19CC17ACA9", u1 = 0.08, v1 = 0.18, u2 = 0.8, v2 = 0.734 } }, -- vise-validate: ignore
        [0xEE888A3E] = { logo = { key = "0x3677E0749B30A4F6", u1 = 0.113, u2 = 0.885, down = 7 }, word = { x = 2, y = 320, w = 66, up = 51.4, colour = { 225, 130, 10 } }, photo = { key = "0xD7EF5CB763EB7494", u1 = 0, v1 = 0.07, u2 = 1, v2 = 0.455 } }, -- vise-validate: ignore
        [0x911F639D] = { logo = { key = "0xCB7A0D546F6ECDA3", u1 = 0.0176, u2 = 0.984, down = 7 }, word = { x = 2, y = 320, w = 66, up = 43.1, colour = { 200, 205, 190 } }, photo = { key = "0xF212712D213A5D04", u1 = 0, v1 = 0, u2 = 0.95, v2 = 0.731 } }, -- vise-validate: ignore
        [0x88B770A7] = { logo = { key = "0x4EC061F40A14A276", u1 = 0.0234, u2 = 0.979, down = 7 }, word = { x = 770, y = 320, w = 116, up = 43.9, colour = { 190, 150, 125 } }, photo = { key = "0x8A2B7D62332369AE", u1 = 0, v1 = 0.02, u2 = 0.8, v2 = 0.635 } }, -- vise-validate: ignore
        [0xBB7B97E7] = { logo = { key = "0x124D6CB48B701124", u1 = 0.191, u2 = 0.809, down = 7 }, word = { x = 514, y = 320, w = 55, up = 51.4, colour = { 225, 85, 120 } }, photo = { key = "0xC194F51B16C0B6E2", u1 = 0.05, v1 = 0.269, u2 = 1, v2 = 1 } }, -- vise-validate: ignore
        [0x9FF78274] = { own = { x = 517, y = 256, w = 246 }, photo = { key = "0x351CF0569D77B965", u1 = 0, v1 = 0, u2 = 0.72, v2 = 0.554 } }, -- vise-validate: ignore
        [0xB12A0A24] = { logo = { key = "0xF338923CA9127005", u1 = 0.0234, u2 = 0.979 }, photo = { key = "0xE168494BD9E98984", u1 = 0.1, v1 = 0.02, u2 = 0.85, v2 = 0.597 } }, -- vise-validate: ignore
        [0xECE4EE09] = { logo = { key = "0x598C01ABC1204E97", u1 = 0.145, u2 = 0.855 }, photo = { key = "0xC877DFBE61112F46", u1 = 0, v1 = 0.12, u2 = 0.72, v2 = 0.674 } }, -- vise-validate: ignore
        [0x3997008B] = { logo = { key = "0x185ABDC6944CCBF2", u1 = 0.0176, u2 = 0.986 }, photo = { key = "0x3254B4427F59FEE5", u1 = 0.22, v1 = 0.36, u2 = 1, v2 = 0.96 } }, -- vise-validate: ignore
        [0x9F251DD8] = { logo = { key = "0x13411CA2CA9F7FEC", u1 = 0.15, u2 = 0.854 }, photo = { key = "0x0FF6186B26B68E31", u1 = 0.05, v1 = 0.08, u2 = 1, v2 = 0.445 } }, -- vise-validate: ignore
        [0x7CF3687B] = { logo = { key = "0x721E80666DD5D217", u1 = 0.0176, u2 = 0.988 }, photo = { key = "0x3CD79BDA92065D6F", u1 = 0, v1 = 0, u2 = 0.72, v2 = 0.554 } }, -- vise-validate: ignore
        [0x66A2E17C] = { logo = { key = "0xD01663DE7A76B993", u1 = 0.16, u2 = 0.842, scale = 1.3 }, photo = { key = "0xC47E5F8BA7DC4566", u1 = 0.2, v1 = 0.2, u2 = 0.92, v2 = 0.754 } }, -- vise-validate: ignore
        [0xE313341F] = { logo = { key = "0x48EAEB76618FC65A", u1 = 0.0293, u2 = 0.957 }, photo = { key = "0x9E3941AFDA026DDC", u1 = 0.04, v1 = 0.17, u2 = 1, v2 = 0.908 } }, -- vise-validate: ignore
        [0x5D863FBE] = { logo = { key = "0x6E38417A2D6AC973", u1 = 0.0254, u2 = 0.961 }, photo = { key = "0x837C5B13CF487FCA", u1 = 0.05, v1 = 0.27, u2 = 1, v2 = 0.635 } }, -- vise-validate: ignore
        [0x929D2EAD] = { logo = { key = "0xBCB487DF9E8740EA", u1 = 0.0215, u2 = 0.98 }, photo = { key = "0x164EC9CED5AC45AC", u1 = 0.2, v1 = 0.15, u2 = 0.92, v2 = 0.704 } }, -- vise-validate: ignore
        [0x9FED6CDE] = { logo = { key = "0xCB7152016ACA04E7", u1 = 0.0684, u2 = 0.93 }, photo = { key = "0xA3FDF680CB3B5905", u1 = 0, v1 = 0.42, u2 = 0.66, v2 = 0.674 } }, -- vise-validate: ignore
        [0xAFFB0292] = { logo = { key = "0xC0E4B3D1A97ED721", u1 = 0.0176, u2 = 0.982 }, photo = { key = "0x17A9E042EFD0BE3D", u1 = 0.1, v1 = 0.28, u2 = 0.82, v2 = 0.834 } }, -- vise-validate: ignore
        [0xC2FCF989] = { logo = { key = "0xFA1FE87451FC0C5A", u1 = 0.0254, u2 = 0.99 }, photo = { key = "0x9927E9E41F772F86", u1 = 0.15, v1 = 0.1, u2 = 0.87, v2 = 0.654 } }, -- vise-validate: ignore
        [0x6A0FC78F] = { logo = { key = "0xAECB0CA4CE12C096", u1 = 0.0195, u2 = 0.982 }, photo = { key = "0x145DF02F32788952", u1 = 0, v1 = 0.2, u2 = 1, v2 = 0.585 } }, -- vise-validate: ignore
        [0x268E4438] = { logo = { key = "0xE6B4A88A41F96999", u1 = 0.0156, u2 = 0.973 }, photo = { key = "0x3084D8B64CB16FB1", u1 = 0.05, v1 = 0.1, u2 = 0.77, v2 = 0.654 } }, -- vise-validate: ignore
        [0x97B6D840] = { logo = { key = "0x03E439F880EB88D0", u1 = 0.152, u2 = 0.836 }, photo = { key = "0x1705CB8EB98DB0EF", u1 = 0.2, v1 = 0.2, u2 = 0.92, v2 = 0.754 } }, -- vise-validate: ignore
        [0x317CA4DC] = { logo = { key = "0xC94440023A4A438F", u1 = 0.115, u2 = 0.887 }, photo = { key = "0xFDDFA7E404925521", u1 = 0.3, v1 = 0.02, u2 = 1, v2 = 0.558 } }, -- vise-validate: ignore
        [0x817EF811] = { logo = { key = "0x68F3CA9ECA5734F4", u1 = 0.0332, u2 = 0.971 }, photo = { key = "0xE900094DFC6A2004", u1 = 0, v1 = 0.27, u2 = 1, v2 = 0.655 } }, -- vise-validate: ignore
        [0xDD9856DC] = { logo = { key = "0xAA657B0E86E604E4", u1 = 0.129, u2 = 0.848 }, photo = { key = "0xA19944DEE25B94AA", u1 = 0, v1 = 0.06, u2 = 0.9, v2 = 0.752 } }, -- vise-validate: ignore
        [0xA61A9B22] = { logo = { key = "0x46E75ABCA563322B", u1 = 0.0156, u2 = 0.988 }, photo = { key = "0x86A9CACEDE46545E", u1 = 0, v1 = 0.05, u2 = 0.92, v2 = 0.404 } }, -- vise-validate: ignore
        [0x8CDBAC58] = { logo = { key = "0x4372C4347ECCF7C1", u1 = 0.0215, u2 = 0.98 }, photo = { key = "0x69D261B718289A74", u1 = 0, v1 = 0, u2 = 0.72, v2 = 0.554 } }, -- vise-validate: ignore
        [0x234881B8] = { logo = { key = "0x4C4FCFB757066BF0", u1 = 0.0371, u2 = 0.969 }, photo = { key = "0x06A491A1C9CA73BB", u1 = 0.36, v1 = 0.45, u2 = 1, v2 = 0.942 } }, -- vise-validate: ignore
        [0x95500196] = { own = { x = 260, y = 0, w = 248 }, photo = { key = "0x07045E6146676BD4", u1 = 0, v1 = 0.62, u2 = 1, v2 = 0.812 } }, -- vise-validate: ignore
        [0x63D03824] = { own = { x = 520, y = 0, w = 244 }, photo = { key = "0x8FB01E170FEEFA95", u1 = 0, v1 = 0, u2 = 0.85, v2 = 0.654 } }, -- vise-validate: ignore
        [0x78CA6A16] = { own = { x = 774, y = 0, w = 245 }, photo = { key = "0x0ABA2FD874294B64", u1 = 0.05, v1 = 0, u2 = 1, v2 = 0.731 } }, -- vise-validate: ignore
        [0xEE0D1E4B] = { own = { x = 260, y = 64, w = 246 }, photo = { key = "0x785F33AFB2855012", u1 = 0, v1 = 0.38, u2 = 1, v2 = 0.765 } }, -- vise-validate: ignore
        [0x8042BE60] = { own = { x = 517, y = 64, w = 246 }, photo = { key = "0xB13331152E3E4D4F", u1 = 0, v1 = 0.28, u2 = 1, v2 = 0.665 } }, -- vise-validate: ignore
        [0x072CD6AD] = { own = { x = 806, y = 64, w = 180 }, photo = { key = "0x955F074ED04C68C4", u1 = 0, v1 = 0, u2 = 0.76, v2 = 0.585 } }, -- vise-validate: ignore
        [0x236396FC] = { own = { x = 778, y = 128, w = 236 }, photo = { key = "0x4D4E609F5AA3ABB9", u1 = 0, v1 = 0.17, u2 = 1, v2 = 0.555 } }, -- vise-validate: ignore
        [0xE8493038] = { own = { x = 6, y = 192, w = 244 }, photo = { key = "0x686CB961DF816DE8", u1 = 0.28, v1 = 0.22, u2 = 1, v2 = 0.774 } }, -- vise-validate: ignore
        [0x56F88783] = { own = { x = 260, y = 192, w = 240 }, photo = { key = "0x71F62617176F0236", u1 = 0, v1 = 0, u2 = 0.85, v2 = 0.654 } }, -- vise-validate: ignore
        [0x7EE80EA1] = { own = { x = 774, y = 192, w = 245 }, photo = { key = "0x208B9093F44BCA72", u1 = 0, v1 = 0.52, u2 = 1, v2 = 0.905 } }, -- vise-validate: ignore
        [0x3BFC3502] = { own = { x = 5, y = 256, w = 246 }, photo = { key = "0x10CC4050E32DD3FF", u1 = 0.08, v1 = 0.315, u2 = 0.94, v2 = 0.646 } }, -- vise-validate: ignore
        [0x4E6F9D4E] = { own = { x = 262, y = 256, w = 246 }, photo = { key = "0x7A35FFB94EF94C75", u1 = 0.25, v1 = 0.22, u2 = 1, v2 = 0.797 } }, -- vise-validate: ignore
    } :: { [number]: Area },
}
