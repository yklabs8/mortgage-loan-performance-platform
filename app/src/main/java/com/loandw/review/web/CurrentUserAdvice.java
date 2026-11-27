package com.loandw.review.web;

import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.ControllerAdvice;
import org.springframework.web.bind.annotation.ModelAttribute;

/**
 * Shared information every page needs: current user name and whether the user is a manager (decides which buttons appear; real permission checks are in SecurityConfig and the service layer).
 */
@ControllerAdvice
public class CurrentUserAdvice {

    @ModelAttribute("username")
    public String username(Authentication auth) {
        return auth == null ? null : auth.getName();
    }

    @ModelAttribute("isManager")
    public boolean manager(Authentication auth) {
        return isManager(auth);
    }

    public static boolean isManager(Authentication auth) {
        return auth != null && auth.getAuthorities().stream()
            .anyMatch(a -> "ROLE_MANAGER".equals(a.getAuthority()));
    }
}
