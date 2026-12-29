def can_download_hd(session):
    # the level code, never the header's label
    return session.badge_level == "gold"
