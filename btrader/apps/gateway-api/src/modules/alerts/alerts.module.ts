import { Module } from '@nestjs/common';
import { JwtModule } from '@nestjs/jwt';
import { AlertsController } from './alerts.controller';
import { SymbolsModule } from '../symbols/symbols.module';

@Module({
  imports: [JwtModule.register({}), SymbolsModule],
  controllers: [AlertsController],
})
export class AlertsModule {}
