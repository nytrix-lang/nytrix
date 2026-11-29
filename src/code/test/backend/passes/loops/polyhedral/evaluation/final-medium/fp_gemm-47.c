/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[2209],b[2209],c[2209];for(long i=0;i<47;i++)for(long j=0;j<47;j++){a[i*47+j]=(i+j+seed)&15;b[i*47+j]=(i*3+j)&7;c[i*47+j]=0;}for(long i=0;i<47;i++)for(long j=0;j<47;j++)for(long k=0;k<47;k++)c[i*47+j]+=a[i*47+k]*b[k*47+j];long sum=0;for(long i=0;i<47;i++)for(long j=0;j<47;j++)sum+=(long)c[i*47+j]*(i+j+1);return sum;}
