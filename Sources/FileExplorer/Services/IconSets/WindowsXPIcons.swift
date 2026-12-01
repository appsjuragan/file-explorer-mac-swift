// MARK: - Windows XP style ("classic") SVGs

/// Original artwork drawn in the style of the Windows XP era: manila folders with a dark
/// outline, glossy gradients, white pages with a folded corner. No Microsoft assets are used.
enum WindowsXPSVGs {
    static let set = ThemeSVGSet(
        folder: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xb" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#F7DC7A"/><stop offset="100%" stop-color="#D9A93A"/></linearGradient>
            <linearGradient id="xf" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#FFF6B8"/><stop offset="55%" stop-color="#FCE27A"/><stop offset="100%" stop-color="#EDBE45"/></linearGradient>
          </defs>
          <path d="M4.5 13a2.5 2.5 0 0 1 2.5-2.500h10.500l3.500 4h20a2.500 2.500 0 0 1 2.500 2.500v21a2.500 2.500 0 0 1-2.500 2.500H7a2.500 2.500 0 0 1-2.500-2.500V13z" fill="url(#xb)" stroke="#9C7A1E" stroke-width="1"/>
          <path d="M4.500 20.500h39V38a2.500 2.500 0 0 1-2.500 2.500H7A2.500 2.500 0 0 1 4.500 38V20.500z" fill="url(#xf)" stroke="#9C7A1E" stroke-width="1"/>
          <path d="M6 22h36" stroke="#FFFDE8" stroke-width="1" opacity="0.9"/>
        </svg>
        """,
        folderOpen: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xb" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#F7DC7A"/><stop offset="100%" stop-color="#D9A93A"/></linearGradient>
            <linearGradient id="xf" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#FFF6B8"/><stop offset="55%" stop-color="#FCE27A"/><stop offset="100%" stop-color="#EDBE45"/></linearGradient>
          </defs>
          <path d="M4.5 13a2.5 2.5 0 0 1 2.5-2.500h10.500l3.500 4h20a2.500 2.500 0 0 1 2.500 2.500v21a2.500 2.500 0 0 1-2.500 2.500H7a2.500 2.500 0 0 1-2.500-2.500V13z" fill="url(#xb)" stroke="#9C7A1E" stroke-width="1"/>
          <rect x="9" y="15" width="29" height="18" fill="#FFFFFF" stroke="#A9B4C8" stroke-width="1"/>
          <rect x="12" y="18" width="20" height="1.500" fill="#9FB0CC"/>
          <rect x="12" y="21.500" width="16" height="1.500" fill="#9FB0CC"/>
          <path d="M2.500 24.500h39a1.500 1.500 0 0 1 1.500 1.800l-2.600 12.200a2.500 2.500 0 0 1-2.400 2H7.800a2.500 2.500 0 0 1-2.400-2L1.200 26.300a1.500 1.500 0 0 1 1.300-1.800z" fill="url(#xf)" stroke="#9C7A1E" stroke-width="1"/>
          <path d="M4 26h37" stroke="#FFFDE8" stroke-width="1" opacity="0.9"/>
        </svg>
        """,
        drive: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xd" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#F4F4F0"/><stop offset="100%" stop-color="#B9B9AE"/></linearGradient>
            <linearGradient id="xt" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#FFFFFF"/><stop offset="100%" stop-color="#DADAD0"/></linearGradient>
          </defs>
          <path d="M9 16h30l5 11H4z" fill="url(#xt)" stroke="#77776C" stroke-width="1" stroke-linejoin="round"/>
          <rect x="4" y="27" width="40" height="10" rx="1.500" fill="url(#xd)" stroke="#77776C" stroke-width="1"/>
          <rect x="8" y="30.500" width="18" height="2" rx="1" fill="#6E6E64"/>
          <rect x="8" y="33.500" width="18" height="1" fill="#FFFFFF" opacity="0.8"/>
          <circle cx="38" cy="32" r="2" fill="#3CCB3C" stroke="#1E7A1E" stroke-width="0.800"/>
        </svg>
        """,
        desktop: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xs" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#3D8BEA"/><stop offset="100%" stop-color="#9CCBF7"/></linearGradient>
            <linearGradient id="xm" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#F6F5EC"/><stop offset="100%" stop-color="#C9C6B4"/></linearGradient>
          </defs>
          <rect x="4" y="6" width="40" height="29" rx="2.500" fill="url(#xm)" stroke="#7B7968" stroke-width="1"/>
          <rect x="8" y="10" width="32" height="21" fill="url(#xs)" stroke="#4A4A42" stroke-width="1"/>
          <path d="M8 31V25.500c6-4.500 12-4.500 17-1.500s10 2.500 15-1.500V31z" fill="#58B030"/>
          <path d="M18 35h12l2 6H16z" fill="#D6D3C2" stroke="#7B7968" stroke-width="1" stroke-linejoin="round"/>
          <rect x="12" y="41" width="24" height="3" rx="1.500" fill="#C9C6B4" stroke="#7B7968" stroke-width="1"/>
        </svg>
        """,
        documents: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xb" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#F7DC7A"/><stop offset="100%" stop-color="#D9A93A"/></linearGradient>
            <linearGradient id="xf" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#FFF6B8"/><stop offset="55%" stop-color="#FCE27A"/><stop offset="100%" stop-color="#EDBE45"/></linearGradient>
          </defs>
          <path d="M4.5 13a2.5 2.5 0 0 1 2.5-2.500h10.500l3.500 4h20a2.500 2.500 0 0 1 2.500 2.500v21a2.500 2.500 0 0 1-2.500 2.500H7a2.500 2.500 0 0 1-2.500-2.500V13z" fill="url(#xb)" stroke="#9C7A1E" stroke-width="1"/>
          <path d="M13 6.500h17l5 5V28H13z" fill="#FFFFFF" stroke="#6F84A8" stroke-width="1" stroke-linejoin="round"/>
          <path d="M30 6.500v5h5" fill="#C9D4E8" stroke="#6F84A8" stroke-width="1" stroke-linejoin="round"/>
          <rect x="16" y="12" width="11" height="1.500" fill="#8A9AB8"/>
          <rect x="16" y="15.500" width="15" height="1.500" fill="#8A9AB8"/>
          <path d="M4.500 20.500h39V38a2.500 2.500 0 0 1-2.500 2.500H7A2.500 2.500 0 0 1 4.500 38V20.500z" fill="url(#xf)" stroke="#9C7A1E" stroke-width="1"/>
          <path d="M6 22h36" stroke="#FFFDE8" stroke-width="1" opacity="0.9"/>
        </svg>
        """,
        downloads: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xb" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#F7DC7A"/><stop offset="100%" stop-color="#D9A93A"/></linearGradient>
            <linearGradient id="xf" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#FFF6B8"/><stop offset="55%" stop-color="#FCE27A"/><stop offset="100%" stop-color="#EDBE45"/></linearGradient>
          </defs>
          <path d="M4.5 13a2.5 2.5 0 0 1 2.5-2.500h10.500l3.500 4h20a2.500 2.500 0 0 1 2.500 2.500v21a2.500 2.500 0 0 1-2.500 2.500H7a2.500 2.500 0 0 1-2.500-2.500V13z" fill="url(#xb)" stroke="#9C7A1E" stroke-width="1"/>
          <path d="M4.500 20.500h39V38a2.500 2.500 0 0 1-2.500 2.500H7A2.500 2.500 0 0 1 4.500 38V20.500z" fill="url(#xf)" stroke="#9C7A1E" stroke-width="1"/>
          <path d="M6 22h36" stroke="#FFFDE8" stroke-width="1" opacity="0.9"/>
        
          <circle cx="33" cy="33" r="8.500" fill="#3DB53D" stroke="#1F7A1F" stroke-width="1"/>
          <path d="M33 28v8m-4-3.500 4 4 4-4" fill="none" stroke="#FFFFFF" stroke-width="2.400" stroke-linecap="round" stroke-linejoin="round"/>
        </svg>
        """,
        pictures: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xb" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#F7DC7A"/><stop offset="100%" stop-color="#D9A93A"/></linearGradient>
            <linearGradient id="xf" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#FFF6B8"/><stop offset="55%" stop-color="#FCE27A"/><stop offset="100%" stop-color="#EDBE45"/></linearGradient>
          </defs>
          <path d="M4.5 13a2.5 2.5 0 0 1 2.5-2.500h10.500l3.500 4h20a2.500 2.500 0 0 1 2.500 2.500v21a2.500 2.500 0 0 1-2.500 2.500H7a2.500 2.500 0 0 1-2.500-2.500V13z" fill="url(#xb)" stroke="#9C7A1E" stroke-width="1"/>
          <path d="M4.500 20.500h39V38a2.500 2.500 0 0 1-2.500 2.500H7A2.500 2.500 0 0 1 4.500 38V20.500z" fill="url(#xf)" stroke="#9C7A1E" stroke-width="1"/>
          <path d="M6 22h36" stroke="#FFFDE8" stroke-width="1" opacity="0.9"/>
        
          <rect x="20" y="25" width="20" height="16" fill="#FFFFFF" stroke="#6F84A8" stroke-width="1"/>
          <rect x="22" y="27" width="16" height="12" fill="#6CB6F5"/>
          <circle cx="34" cy="30.500" r="1.800" fill="#FFE14D"/>
          <path d="M22 39v-3.500l4.500-4 4 3.500 3-2 4.500 3.500V39z" fill="#58B030"/>
        </svg>
        """,
        music: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xb" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#F7DC7A"/><stop offset="100%" stop-color="#D9A93A"/></linearGradient>
            <linearGradient id="xf" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#FFF6B8"/><stop offset="55%" stop-color="#FCE27A"/><stop offset="100%" stop-color="#EDBE45"/></linearGradient>
          </defs>
          <path d="M4.5 13a2.5 2.5 0 0 1 2.5-2.500h10.500l3.500 4h20a2.500 2.500 0 0 1 2.500 2.500v21a2.500 2.500 0 0 1-2.500 2.500H7a2.500 2.500 0 0 1-2.500-2.500V13z" fill="url(#xb)" stroke="#9C7A1E" stroke-width="1"/>
          <path d="M4.500 20.500h39V38a2.500 2.500 0 0 1-2.500 2.500H7A2.500 2.500 0 0 1 4.500 38V20.500z" fill="url(#xf)" stroke="#9C7A1E" stroke-width="1"/>
          <path d="M6 22h36" stroke="#FFFDE8" stroke-width="1" opacity="0.9"/>
        
          <path d="M29 37.500V26l9-2.500v11.500" fill="none" stroke="#1D4FB8" stroke-width="2.200" stroke-linejoin="round"/>
          <ellipse cx="26.500" cy="37.500" rx="3.200" ry="2.500" fill="#1D4FB8"/>
          <ellipse cx="35.500" cy="35" rx="3.200" ry="2.500" fill="#1D4FB8"/>
        </svg>
        """,
        videos: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xb" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#F7DC7A"/><stop offset="100%" stop-color="#D9A93A"/></linearGradient>
            <linearGradient id="xf" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#FFF6B8"/><stop offset="55%" stop-color="#FCE27A"/><stop offset="100%" stop-color="#EDBE45"/></linearGradient>
          </defs>
          <path d="M4.5 13a2.5 2.5 0 0 1 2.5-2.500h10.500l3.500 4h20a2.500 2.500 0 0 1 2.500 2.500v21a2.500 2.500 0 0 1-2.500 2.500H7a2.500 2.500 0 0 1-2.500-2.500V13z" fill="url(#xb)" stroke="#9C7A1E" stroke-width="1"/>
          <path d="M4.500 20.500h39V38a2.500 2.500 0 0 1-2.500 2.500H7A2.500 2.500 0 0 1 4.500 38V20.500z" fill="url(#xf)" stroke="#9C7A1E" stroke-width="1"/>
          <path d="M6 22h36" stroke="#FFFDE8" stroke-width="1" opacity="0.9"/>
        
          <rect x="20" y="25" width="21" height="15" rx="1" fill="#3A3A3A" stroke="#1C1C1C" stroke-width="1"/>
          <rect x="24" y="27.500" width="13" height="10" fill="#8FC6FF"/>
          <rect x="21.300" y="27" width="1.700" height="2" fill="#FFFFFF"/><rect x="21.300" y="31.500" width="1.700" height="2" fill="#FFFFFF"/><rect x="21.300" y="36" width="1.700" height="2" fill="#FFFFFF"/>
          <rect x="38" y="27" width="1.700" height="2" fill="#FFFFFF"/><rect x="38" y="31.500" width="1.700" height="2" fill="#FFFFFF"/><rect x="38" y="36" width="1.700" height="2" fill="#FFFFFF"/>
        </svg>
        """,
        home: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xr" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#E8573A"/><stop offset="100%" stop-color="#B5301A"/></linearGradient>
            <linearGradient id="xw" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#FFFBEA"/><stop offset="100%" stop-color="#E9DDB5"/></linearGradient>
          </defs>
          <path d="M10 23h28v18.500H10z" fill="url(#xw)" stroke="#8A7A4A" stroke-width="1" stroke-linejoin="round"/>
          <path d="M24 5.500 3.500 24.500h6L24 11.500l14.500 13h6z" fill="url(#xr)" stroke="#7A1E10" stroke-width="1" stroke-linejoin="round"/>
          <rect x="32" y="8" width="4.500" height="8" fill="#B5301A" stroke="#7A1E10" stroke-width="1"/>
          <rect x="20" y="29" width="8" height="12.500" fill="#8A5A2B" stroke="#5C3A18" stroke-width="1"/>
          <rect x="13" y="27" width="5" height="5" fill="#8FC6FF" stroke="#4A6C9A" stroke-width="0.800"/>
          <rect x="30" y="27" width="5" height="5" fill="#8FC6FF" stroke="#4A6C9A" stroke-width="0.800"/>
        </svg>
        """,
        pdf: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xp" x1="0%" y1="0%" x2="100%" y2="100%"><stop offset="0%" stop-color="#FFFFFF"/><stop offset="100%" stop-color="#DCE4F2"/></linearGradient>
          </defs>
          <path d="M10.500 4.500h18l9 9v29a1.500 1.500 0 0 1-1.500 1.500H10.500A1.500 1.500 0 0 1 9 42.500V6a1.500 1.500 0 0 1 1.500-1.500z" fill="url(#xp)" stroke="#6F84A8" stroke-width="1"/>
          <path d="M28.500 4.500v7.500a1.500 1.500 0 0 0 1.500 1.500h7.500z" fill="#C9D4E8" stroke="#6F84A8" stroke-width="1" stroke-linejoin="round"/>
          <rect x="5" y="24" width="26" height="13" rx="2" fill="#D8321E" stroke="#8E1B0E" stroke-width="1"/>
          <text x="18" y="34" font-family="Tahoma, Verdana, sans-serif" font-size="9" font-weight="bold" fill="#ffffff" text-anchor="middle">PDF</text>
          <rect x="34" y="20" width="0" height="0"/>
        </svg>
        """,
        doc: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xp" x1="0%" y1="0%" x2="100%" y2="100%"><stop offset="0%" stop-color="#FFFFFF"/><stop offset="100%" stop-color="#DCE4F2"/></linearGradient>
          </defs>
          <path d="M10.500 4.500h18l9 9v29a1.500 1.500 0 0 1-1.500 1.500H10.500A1.500 1.500 0 0 1 9 42.500V6a1.500 1.500 0 0 1 1.500-1.500z" fill="url(#xp)" stroke="#6F84A8" stroke-width="1"/>
          <path d="M28.500 4.500v7.500a1.500 1.500 0 0 0 1.500 1.500h7.500z" fill="#C9D4E8" stroke="#6F84A8" stroke-width="1" stroke-linejoin="round"/>
        
          <rect x="14" y="18" width="18" height="1.500" fill="#8A9AB8"/>
          <rect x="14" y="22" width="18" height="1.500" fill="#8A9AB8"/>
          <rect x="5" y="26" width="17" height="15" rx="1.500" fill="#2A5DB8" stroke="#163A7E" stroke-width="1"/>
          <path d="M8.500 30l2 8 3-6 3 6 2-8" fill="none" stroke="#FFFFFF" stroke-width="1.800" stroke-linejoin="round" stroke-linecap="round"/>
        </svg>
        """,
        spreadsheet: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xp" x1="0%" y1="0%" x2="100%" y2="100%"><stop offset="0%" stop-color="#FFFFFF"/><stop offset="100%" stop-color="#DCE4F2"/></linearGradient>
          </defs>
          <path d="M10.500 4.500h18l9 9v29a1.500 1.500 0 0 1-1.500 1.500H10.500A1.500 1.500 0 0 1 9 42.500V6a1.500 1.500 0 0 1 1.500-1.500z" fill="url(#xp)" stroke="#6F84A8" stroke-width="1"/>
          <path d="M28.500 4.500v7.500a1.500 1.500 0 0 0 1.500 1.500h7.500z" fill="#C9D4E8" stroke="#6F84A8" stroke-width="1" stroke-linejoin="round"/>
        
          <rect x="14" y="17" width="19" height="14" fill="#FFFFFF" stroke="#2E8B3C" stroke-width="1"/>
          <path d="M14 21.700h19M14 26.300h19M20.300 17v14M26.700 17v14" stroke="#2E8B3C" stroke-width="1"/>
          <rect x="5" y="28" width="17" height="14" rx="1.500" fill="#2E8B3C" stroke="#17571F" stroke-width="1"/>
          <path d="M9.500 31.500l8 7m0-7-8 7" stroke="#FFFFFF" stroke-width="2" stroke-linecap="round"/>
        </svg>
        """,
        presentation: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xp" x1="0%" y1="0%" x2="100%" y2="100%"><stop offset="0%" stop-color="#FFFFFF"/><stop offset="100%" stop-color="#DCE4F2"/></linearGradient>
          </defs>
          <path d="M10.500 4.500h18l9 9v29a1.500 1.500 0 0 1-1.500 1.500H10.500A1.500 1.500 0 0 1 9 42.500V6a1.500 1.500 0 0 1 1.500-1.500z" fill="url(#xp)" stroke="#6F84A8" stroke-width="1"/>
          <path d="M28.500 4.500v7.500a1.500 1.500 0 0 0 1.500 1.500h7.500z" fill="#C9D4E8" stroke="#6F84A8" stroke-width="1" stroke-linejoin="round"/>
        
          <rect x="14" y="16" width="19" height="13" fill="#FFF4E0" stroke="#D2691E" stroke-width="1"/>
          <rect x="17" y="23" width="3" height="4" fill="#D2691E"/><rect x="22" y="20" width="3" height="7" fill="#E8922E"/><rect x="27" y="18" width="3" height="9" fill="#D2691E"/>
          <rect x="5" y="28" width="17" height="14" rx="1.500" fill="#D2571E" stroke="#8A3410" stroke-width="1"/>
          <path d="M10.500 39v-8h3.500a2.500 2.500 0 0 1 0 5h-3.500" fill="none" stroke="#FFFFFF" stroke-width="2" stroke-linejoin="round" stroke-linecap="round"/>
        </svg>
        """,
        archive: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xb" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#F7DC7A"/><stop offset="100%" stop-color="#D9A93A"/></linearGradient>
            <linearGradient id="xf" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#FFF6B8"/><stop offset="55%" stop-color="#FCE27A"/><stop offset="100%" stop-color="#EDBE45"/></linearGradient>
          </defs>
          <path d="M4.5 13a2.5 2.5 0 0 1 2.5-2.500h10.500l3.500 4h20a2.500 2.500 0 0 1 2.500 2.500v21a2.500 2.500 0 0 1-2.500 2.500H7a2.500 2.500 0 0 1-2.500-2.500V13z" fill="url(#xb)" stroke="#9C7A1E" stroke-width="1"/>
          <path d="M4.500 20.500h39V38a2.500 2.500 0 0 1-2.500 2.500H7A2.500 2.500 0 0 1 4.500 38V20.500z" fill="url(#xf)" stroke="#9C7A1E" stroke-width="1"/>
          <path d="M6 22h36" stroke="#FFFDE8" stroke-width="1" opacity="0.9"/>
        
          <rect x="21.500" y="11" width="5" height="30" fill="#E6E6E6" stroke="#6B6B6B" stroke-width="1"/>
          <path d="M21.500 14.500h5M21.500 18h5M21.500 21.500h5M21.500 25h5M21.500 28.500h5M21.500 32h5" stroke="#6B6B6B" stroke-width="1"/>
          <rect x="20" y="33" width="8" height="6.500" rx="1.500" fill="#C9C9C9" stroke="#5A5A5A" stroke-width="1"/>
          <rect x="22.500" y="35" width="3" height="2.500" rx="0.800" fill="#5A5A5A"/>
        </svg>
        """,
        code: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xp" x1="0%" y1="0%" x2="100%" y2="100%"><stop offset="0%" stop-color="#FFFFFF"/><stop offset="100%" stop-color="#DCE4F2"/></linearGradient>
          </defs>
          <path d="M10.500 4.500h18l9 9v29a1.500 1.500 0 0 1-1.500 1.500H10.500A1.500 1.500 0 0 1 9 42.500V6a1.500 1.500 0 0 1 1.500-1.500z" fill="url(#xp)" stroke="#6F84A8" stroke-width="1"/>
          <path d="M28.500 4.500v7.500a1.500 1.500 0 0 0 1.500 1.500h7.500z" fill="#C9D4E8" stroke="#6F84A8" stroke-width="1" stroke-linejoin="round"/>
        
          <path d="M19 21l-5 5.500 5 5.500M27 21l5 5.500-5 5.500" fill="none" stroke="#2A5DB8" stroke-width="2.200" stroke-linecap="round" stroke-linejoin="round"/>
          <path d="M24.500 19.500l-3 14" stroke="#D8321E" stroke-width="2" stroke-linecap="round"/>
        </svg>
        """,
        swift: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xp" x1="0%" y1="0%" x2="100%" y2="100%"><stop offset="0%" stop-color="#FFFFFF"/><stop offset="100%" stop-color="#DCE4F2"/></linearGradient>
          </defs>
          <path d="M10.500 4.500h18l9 9v29a1.500 1.500 0 0 1-1.500 1.500H10.500A1.500 1.500 0 0 1 9 42.500V6a1.500 1.500 0 0 1 1.500-1.500z" fill="url(#xp)" stroke="#6F84A8" stroke-width="1"/>
          <path d="M28.500 4.500v7.500a1.500 1.500 0 0 0 1.500 1.500h7.500z" fill="#C9D4E8" stroke="#6F84A8" stroke-width="1" stroke-linejoin="round"/>
          <rect x="5" y="24" width="26" height="13" rx="2" fill="#E8642A" stroke="#9A3A12" stroke-width="1"/>
          <text x="18" y="33.200" font-family="Tahoma, Verdana, sans-serif" font-size="7" font-weight="bold" fill="#ffffff" text-anchor="middle">SWIFT</text>
        </svg>
        """,
        python: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xp" x1="0%" y1="0%" x2="100%" y2="100%"><stop offset="0%" stop-color="#FFFFFF"/><stop offset="100%" stop-color="#DCE4F2"/></linearGradient>
          </defs>
          <path d="M10.500 4.500h18l9 9v29a1.500 1.500 0 0 1-1.500 1.500H10.500A1.500 1.500 0 0 1 9 42.500V6a1.500 1.500 0 0 1 1.500-1.500z" fill="url(#xp)" stroke="#6F84A8" stroke-width="1"/>
          <path d="M28.500 4.500v7.500a1.500 1.500 0 0 0 1.500 1.500h7.500z" fill="#C9D4E8" stroke="#6F84A8" stroke-width="1" stroke-linejoin="round"/>
        
          <path d="M17 17h8a3 3 0 0 1 3 3v5h-8a3 3 0 0 0-3 3v2h-2a3 3 0 0 1-3-3v-5a5 5 0 0 1 5-5z" fill="#3572A5" stroke="#1F4A73" stroke-width="0.800"/>
          <path d="M30 39h-8a3 3 0 0 1-3-3v-5h8a3 3 0 0 0 3-3v-2h2a3 3 0 0 1 3 3v5a5 5 0 0 1-5 5z" fill="#F2C53D" stroke="#A8841A" stroke-width="0.800"/>
          <circle cx="19.500" cy="20" r="1.100" fill="#FFFFFF"/><circle cx="27.500" cy="36" r="1.100" fill="#FFFFFF"/>
        </svg>
        """,
        json: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xp" x1="0%" y1="0%" x2="100%" y2="100%"><stop offset="0%" stop-color="#FFFFFF"/><stop offset="100%" stop-color="#DCE4F2"/></linearGradient>
          </defs>
          <path d="M10.500 4.500h18l9 9v29a1.500 1.500 0 0 1-1.500 1.500H10.500A1.500 1.500 0 0 1 9 42.500V6a1.500 1.500 0 0 1 1.500-1.500z" fill="url(#xp)" stroke="#6F84A8" stroke-width="1"/>
          <path d="M28.500 4.500v7.500a1.500 1.500 0 0 0 1.500 1.500h7.500z" fill="#C9D4E8" stroke="#6F84A8" stroke-width="1" stroke-linejoin="round"/>
        
          <path d="M20 18c-3 0-3 1.500-3 4s0 4-3 4.500c3 0.500 3 2 3 4.500s0 4 3 4" fill="none" stroke="#7A4FB8" stroke-width="2.200" stroke-linecap="round" stroke-linejoin="round"/>
          <path d="M27 18c3 0 3 1.500 3 4s0 4 3 4.500c-3 0.500-3 2-3 4.500s0 4-3 4" fill="none" stroke="#7A4FB8" stroke-width="2.200" stroke-linecap="round" stroke-linejoin="round"/>
        </svg>
        """,
        text: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xn" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#FFFFFF"/><stop offset="100%" stop-color="#E4EAF5"/></linearGradient>
            <linearGradient id="xc" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#5E9BEA"/><stop offset="100%" stop-color="#2A5DB8"/></linearGradient>
          </defs>
          <rect x="9" y="8" width="30" height="35.500" rx="1.500" fill="url(#xn)" stroke="#6F84A8" stroke-width="1"/>
          <rect x="9" y="8" width="30" height="7" rx="1.500" fill="url(#xc)" stroke="#163A7E" stroke-width="1"/>
          <g fill="#F4F4F0" stroke="#5A5A5A" stroke-width="0.800"><rect x="13" y="4.500" width="2.400" height="7" rx="1.200"/><rect x="19" y="4.500" width="2.400" height="7" rx="1.200"/><rect x="25" y="4.500" width="2.400" height="7" rx="1.200"/><rect x="31" y="4.500" width="2.400" height="7" rx="1.200"/></g>
          <rect x="13" y="20" width="22" height="1.500" fill="#8A9AB8"/>
          <rect x="13" y="24.500" width="22" height="1.500" fill="#8A9AB8"/>
          <rect x="13" y="29" width="22" height="1.500" fill="#8A9AB8"/>
          <rect x="13" y="33.500" width="15" height="1.500" fill="#8A9AB8"/>
        </svg>
        """,
        image: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xp" x1="0%" y1="0%" x2="100%" y2="100%"><stop offset="0%" stop-color="#FFFFFF"/><stop offset="100%" stop-color="#DCE4F2"/></linearGradient>
          </defs>
          <path d="M10.500 4.500h18l9 9v29a1.500 1.500 0 0 1-1.500 1.500H10.500A1.500 1.500 0 0 1 9 42.500V6a1.500 1.500 0 0 1 1.500-1.500z" fill="url(#xp)" stroke="#6F84A8" stroke-width="1"/>
          <path d="M28.500 4.500v7.500a1.500 1.500 0 0 0 1.500 1.500h7.500z" fill="#C9D4E8" stroke="#6F84A8" stroke-width="1" stroke-linejoin="round"/>
        
          <rect x="13" y="18" width="21" height="19" fill="#FFFFFF" stroke="#6F84A8" stroke-width="1"/>
          <rect x="15" y="20" width="17" height="15" fill="#6CB6F5"/>
          <circle cx="27.500" cy="24.500" r="2.200" fill="#FFE14D"/>
          <path d="M15 35v-4.500l5-4.500 4.500 4 3-2 4.500 3.500V35z" fill="#58B030"/>
        </svg>
        """,
        audio: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xp" x1="0%" y1="0%" x2="100%" y2="100%"><stop offset="0%" stop-color="#FFFFFF"/><stop offset="100%" stop-color="#DCE4F2"/></linearGradient>
          </defs>
          <path d="M10.500 4.500h18l9 9v29a1.500 1.500 0 0 1-1.500 1.500H10.500A1.500 1.500 0 0 1 9 42.500V6a1.500 1.500 0 0 1 1.500-1.500z" fill="url(#xp)" stroke="#6F84A8" stroke-width="1"/>
          <path d="M28.500 4.500v7.500a1.500 1.500 0 0 0 1.500 1.500h7.500z" fill="#C9D4E8" stroke="#6F84A8" stroke-width="1" stroke-linejoin="round"/>
        
          <path d="M20 34.500V20.500l11-3v13.500" fill="none" stroke="#1D4FB8" stroke-width="2.400" stroke-linejoin="round"/>
          <ellipse cx="17" cy="34.500" rx="3.800" ry="3" fill="#1D4FB8"/>
          <ellipse cx="28" cy="31" rx="3.800" ry="3" fill="#1D4FB8"/>
        </svg>
        """,
        video: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xp" x1="0%" y1="0%" x2="100%" y2="100%"><stop offset="0%" stop-color="#FFFFFF"/><stop offset="100%" stop-color="#DCE4F2"/></linearGradient>
          </defs>
          <path d="M10.500 4.500h18l9 9v29a1.500 1.500 0 0 1-1.500 1.500H10.500A1.500 1.500 0 0 1 9 42.500V6a1.500 1.500 0 0 1 1.500-1.500z" fill="url(#xp)" stroke="#6F84A8" stroke-width="1"/>
          <path d="M28.500 4.500v7.500a1.500 1.500 0 0 0 1.500 1.500h7.500z" fill="#C9D4E8" stroke="#6F84A8" stroke-width="1" stroke-linejoin="round"/>
        
          <rect x="12" y="18" width="23" height="18" rx="1" fill="#3A3A3A" stroke="#1C1C1C" stroke-width="1"/>
          <rect x="16.500" y="21" width="14" height="12" fill="#8FC6FF"/>
          <path d="M21.500 23.500v7l6-3.500z" fill="#FFFFFF"/>
          <g fill="#FFFFFF"><rect x="13.300" y="20" width="1.900" height="2.200"/><rect x="13.300" y="25.900" width="1.900" height="2.200"/><rect x="13.300" y="31.800" width="1.900" height="2.200"/><rect x="31.800" y="20" width="1.900" height="2.200"/><rect x="31.800" y="25.900" width="1.900" height="2.200"/><rect x="31.800" y="31.800" width="1.900" height="2.200"/></g>
        </svg>
        """,
        package: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xk" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#E9C98A"/><stop offset="100%" stop-color="#B98A45"/></linearGradient>
            <linearGradient id="xo" x1="0%" y1="0%" x2="100%" y2="100%"><stop offset="0%" stop-color="#FFFFFF"/><stop offset="100%" stop-color="#B8C4D8"/></linearGradient>
          </defs>
          <path d="M6 17l18-8 18 8v19l-18 8-18-8z" fill="url(#xk)" stroke="#7A5520" stroke-width="1" stroke-linejoin="round"/>
          <path d="M6 17l18 8 18-8M24 25v19" fill="none" stroke="#7A5520" stroke-width="1" stroke-linejoin="round"/>
          <path d="M15 13l18 8v6l-4 1.800v-6L11 15z" fill="#F4E3BB" stroke="#7A5520" stroke-width="0.800" stroke-linejoin="round"/>
          <circle cx="35" cy="35" r="8.500" fill="url(#xo)" stroke="#5A6A86" stroke-width="1"/>
          <circle cx="35" cy="35" r="2.300" fill="#FFFFFF" stroke="#5A6A86" stroke-width="1"/>
          <path d="M29 31a7 7 0 0 1 5-3" fill="none" stroke="#7BD0F5" stroke-width="1.600" stroke-linecap="round"/>
        </svg>
        """,
        file: """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <defs>
            <linearGradient id="xp" x1="0%" y1="0%" x2="100%" y2="100%"><stop offset="0%" stop-color="#FFFFFF"/><stop offset="100%" stop-color="#DCE4F2"/></linearGradient>
          </defs>
          <path d="M10.500 4.500h18l9 9v29a1.500 1.500 0 0 1-1.500 1.500H10.500A1.500 1.500 0 0 1 9 42.500V6a1.500 1.500 0 0 1 1.500-1.500z" fill="url(#xp)" stroke="#6F84A8" stroke-width="1"/>
          <path d="M28.500 4.500v7.500a1.500 1.500 0 0 0 1.500 1.500h7.500z" fill="#C9D4E8" stroke="#6F84A8" stroke-width="1" stroke-linejoin="round"/>
        
          <rect x="14" y="20" width="18" height="1.500" fill="#C3CDE0"/>
          <rect x="14" y="24.500" width="18" height="1.500" fill="#C3CDE0"/>
          <rect x="14" y="29" width="18" height="1.500" fill="#C3CDE0"/>
          <rect x="14" y="33.500" width="11" height="1.500" fill="#C3CDE0"/>
        </svg>
        """
    )
}
