import { Module } from '@nestjs/common';
import { JwtModule } from '@nestjs/jwt';
import { AlertsController } from './alerts.controller';

@Module({
  imports: [JwtModule.register({})],
  controllers: [AlertsController],
})
export class AlertsModule {}
