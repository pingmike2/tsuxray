#ifndef TSX_ENTITLEMENTS_H
#define TSX_ENTITLEMENTS_H

/* 当前进程实际被授予的 application-groups（Security 私有 API，见 entitlements.c）。
   返回以 NULL 结尾的字符串数组，用 tsx_free_groups 释放。 */
char **tsx_entitled_groups(void);
void tsx_free_groups(char **groups);

#endif
